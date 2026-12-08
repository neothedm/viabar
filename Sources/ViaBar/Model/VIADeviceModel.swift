import Foundation
import SwiftUI
import AppKit

/// One VIA keyboard, described by a VIA definition JSON. Owns its own HID
/// connection and keeps scanning for the keyboard while the app runs.
@MainActor
final class VIADeviceModel: ObservableObject {
    enum Tab: String, CaseIterable {
        case configure = "Keymap"
        case lighting = "Lighting"
        case profiles = "Profiles"
        case settings = "Settings"
    }

    /// Stable identifier used by the menu and window sidebar.
    let id: String

    // Connection
    @Published var connectionState: VIAKeyboard.ConnectionState = .disconnected
    @Published var statusMessage: String = ""

    // Definition
    @Published private(set) var definition: KeyboardDefinition?
    @Published private(set) var definitionURL: URL?

    // Keymap
    @Published var layerCount: Int = 4
    /// VIA protocol version reported by the firmware; 12+ uses QMK's newer keycode numbers.
    @Published private(set) var protocolVersion: Int = 0
    @Published var layers: [[UInt16]] = []
    @Published var selectedLayer: Int = 0
    @Published var selectedKey: PlacedKey?
    @Published var isLoadingKeymap: Bool = false
    @Published var keymapError: String?

    // Lighting
    @Published var lightingLeaves: [MenuSection] = []
    @Published var lightingValues: [String: [UInt8]] = [:]

    // Profiles (saved keymap + lighting snapshots, stored by the app)
    @Published var profiles: [KeyboardProfile] = []
    @Published var activeProfileID: UUID? {
        didSet { if oldValue != activeProfileID { saveState() } }
    }
    /// Where each profile is stored, by profile ID.
    var profileFiles: [UUID: URL] = [:]
    @Published var isApplyingProfile: Bool = false

    // Window tab to show for this device.
    @Published var tab: Tab = .configure

    // Custom keycode base (0x5f80 for old firmware)
    @Published var customKeycodeBase: UInt16 = KeycodeCatalog.defaultCustomKeycodeBase {
        didSet { if oldValue != customKeycodeBase { saveState() } }
    }

    /// This keyboard's folder in ~/.config/viabar/keyboards.
    let folder: DeviceFolder
    /// Files in the folder that couldn't be read at the last reload.
    @Published var fileWarnings: [String] = []
    var isReloadingFiles = false

    private var keyboard: VIAKeyboard?
    private(set) var protocolAPI: VIAProtocol?

    init(definition: KeyboardDefinition, url: URL?) {
        id = String(format: "via-%04x-%04x", definition.vendorID, definition.productID)
        self.definition = definition
        self.definitionURL = url

        folder = DeviceFolder(vendorID: definition.vendorID, productID: definition.productID,
                              name: definition.name)
        reloadFiles()

        rebuildLightingLeaves()
        start()
    }

    var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    var deviceName: String {
        if case .connected(_, _, let name) = connectionState { return name }
        return definition?.name ?? "Keyboard"
    }

    var vendorID: Int { definition?.vendorID ?? 0 }
    var productID: Int { definition?.productID ?? 0 }

    // MARK: - Connection

    func start() {
        guard keyboard == nil, let def = definition else { return }
        let kb = VIAKeyboard(vendorID: def.vendorID, productID: def.productID)
        kb.onStateChange = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                self.connectionState = state
                switch state {
                case .connected:
                    self.statusMessage = ""
                    Task { await self.onConnected() }
                case .failed(let message):
                    self.statusMessage = message
                case .searching:
                    self.statusMessage = ""
                    self.layers = []
                default:
                    break
                }
            }
        }
        keyboard = kb
        kb.start()
    }

    func stop() {
        keyboard?.stop()
        keyboard = nil
        protocolAPI = nil
    }

    private func onConnected() async {
        guard let kb = keyboard else { return }
        let api = VIAProtocol(kb)
        protocolAPI = api
        protocolVersion = (try? await api.getProtocolVersion()) ?? 0
        await loadKeymap()
        await refreshLighting()
        await syncLighting(api)
        startLightingWatch()
    }

    // MARK: - Remembered lighting
    //
    // The keyboard forgets lighting changes when it restarts (e.g. when the Mac
    // or dock power-cycles USB on sleep/wake) and comes back with its old
    // effect. ViaBar remembers the last lighting and puts it back when the
    // keyboard has just started; otherwise it adopts what the keyboard has, so
    // changes made with the keyboard's own lighting keys are remembered too.

    /// Lighting to keep; saved in keyboard.json.
    var rememberedLighting: [String: [UInt8]] {
        get { folder.loadState { _ in }.lighting ?? [:] }
    }

    func rememberLighting(_ values: [String: [UInt8]]) {
        guard !values.isEmpty else { return }
        var state = folder.loadState { _ in }
        guard state.lighting != values else { return }
        state.lighting = values
        folder.saveState(state)
    }

    /// Keyboards that have been up less than this have just restarted
    /// (used when ViaBar hasn't seen the keyboard before).
    private static let freshStart: UInt32 = 90_000

    /// When the keyboard last started, worked out from its uptime. A restart
    /// can happen while the Mac sleeps and ViaBar isn't watching, so a fresh
    /// uptime alone isn't enough: a changed start time means it restarted.
    private var keyboardStartedAt: Date?

    private func keyboardRestarted(_ api: VIAProtocol) async -> Bool {
        guard let uptime = try? await api.getUptime() else { return false }
        let started = Date().addingTimeInterval(-Double(uptime) / 1000)
        defer { keyboardStartedAt = started }
        if let known = keyboardStartedAt {
            return abs(started.timeIntervalSince(known)) > 120
        }
        return uptime < Self.freshStart
    }

    /// After a restart, put the remembered lighting back; otherwise remember
    /// what the keyboard has (so changes made with its own keys stick).
    private func syncLighting(_ api: VIAProtocol) async {
        let wanted = rememberedLighting
        let restarted = await keyboardRestarted(api)
        guard restarted, !wanted.isEmpty, wanted != lightingValues.filter({ wanted[$0.key] != nil }) else {
            rememberLighting(lightingValues)
            return
        }
        NSLog("[ViaBar] keyboard restarted with different lighting; restoring")
        for leaf in lightingLeaves {
            guard case .leaf(_, _, let id, let channel, let command, _, _, _) = leaf.kind,
                  let id, let channel, let command,
                  let bytes = wanted[id], lightingValues[id] != bytes else { continue }
            do {
                try await api.setCustomMenuValue(channel: channel, command: command, values: bytes)
                lightingValues[id] = bytes
            } catch {
                NSLog("[ViaBar] couldn't restore %@: %@", id, error.localizedDescription)
            }
        }
    }

    private var lightingWatch: Task<Void, Never>?

    /// Re-read lighting now and then: restores it if the keyboard restarted,
    /// otherwise remembers changes made on the keyboard.
    private func startLightingWatch() {
        lightingWatch?.cancel()
        lightingWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self, self.isConnected, !self.isApplyingProfile,
                      let api = self.protocolAPI else { continue }
                await self.refreshLighting()
                await self.syncLighting(api)
            }
        }
    }

    // MARK: - Keymap

    func loadKeymap() async {
        guard let api = protocolAPI, let def = definition else { return }
        isLoadingKeymap = true
        keymapError = nil
        defer { isLoadingKeymap = false }
        do {
            layerCount = try await api.getLayerCount()
            var newLayers: [[UInt16]] = []
            for layer in 0..<layerCount {
                newLayers.append(try await api.readLayer(matrixRows: def.matrixRows,
                                                          matrixCols: def.matrixCols,
                                                          layer: layer))
            }
            layers = newLayers
        } catch {
            keymapError = error.localizedDescription
        }
    }

    func currentKeycode(row: Int, col: Int) -> UInt16 {
        guard selectedLayer < layers.count else { return 0 }
        let cols = definition?.matrixCols ?? 8
        let idx = row * cols + col
        guard idx < layers[selectedLayer].count else { return 0 }
        return layers[selectedLayer][idx]
    }

    func setKey(row: Int, col: Int, value: UInt16) {
        guard let api = protocolAPI else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await api.setKey(layer: self.selectedLayer, row: row, col: col, value: value)
                let cols = self.definition?.matrixCols ?? 8
                let idx = row * cols + col
                if self.selectedLayer < self.layers.count, idx < self.layers[self.selectedLayer].count {
                    self.layers[self.selectedLayer][idx] = value
                }
                self.keymapError = nil
            } catch {
                self.keymapError = error.localizedDescription
            }
        }
    }

    /// Keycode numbering for this firmware.
    var keycodeTable: KeycodeCatalog.Table {
        var table = KeycodeCatalog.table(forProtocol: protocolVersion)
        // Old firmware differs on where custom keycodes start; let the user choose.
        if protocolVersion < 12 { table.customKeycodeBase = customKeycodeBase }
        return table
    }

    /// Keycap label: the character or symbol on the key (e.g. "A", ";", "⌃C", "Fn1").
    func keycodeLabel(_ value: UInt16) -> String {
        if let action = ActionLibrary.shared.action(forQMK: value) { return "⚡ " + action.name }
        return KeycodeCatalog.displayLabel(for: value, table: keycodeTable,
                                    customKeycodes: definition?.customKeycodes ?? [])
    }

    /// QMK identifier (e.g. "KC_A", "MO(1)"), for the key editor.
    func keycodeName(_ value: UInt16) -> String {
        KeycodeCatalog.label(for: value, table: keycodeTable,
                             customKeycodes: definition?.customKeycodes ?? [])
    }

    // MARK: - Layer names

    /// For each layer reached by holding a key (MO/LT/TT), the layer that key sits on.
    private var fnLayerSources: [Int: Int] {
        let table = keycodeTable
        var sources: [Int: Int] = [:]
        for (layer, keys) in layers.enumerated() {
            for value in keys {
                var target: Int?
                if let (op, l) = table.decodeLayerOp(value), op == .momentary || op == .tapToggle { target = l }
                if let (l, _) = table.decodeLayerTap(value) { target = l }
                if let target, target != layer, target < layers.count, sources[target] == nil {
                    sources[target] = layer
                }
            }
        }
        return sources
    }

    /// Readable layer names: "Base", "Fn", "Base 2", "Fn (Base 2)"…
    var layerNames: [String] {
        let count = max(layerCount, 1)
        let fnSources = fnLayerSources
        let baseLayers = (0..<count).filter { fnSources[$0] == nil }
        func baseName(_ layer: Int) -> String {
            let i = baseLayers.firstIndex(of: layer) ?? 0
            return i == 0 ? "Base" : "Base \(i + 1)"
        }
        return (0..<count).map { layer in
            guard let source = fnSources[layer] else { return baseName(layer) }
            return source == baseLayers.first ? "Fn" : "Fn (\(baseName(source)))"
        }
    }

    func layerName(_ layer: Int) -> String {
        let names = layerNames
        return layer < names.count ? names[layer] : "Layer \(layer)"
    }

    /// The layer a Fn layer is reached from, if `layer` is one.
    func fnSourceLayer(of layer: Int) -> Int? { fnLayerSources[layer] }

    /// The hold key on `source` that opens `layer`, e.g. "Fn1" or "Space/Fn1".
    func fnKeyLabel(opening layer: Int, from source: Int) -> String {
        let table = keycodeTable
        guard source < layers.count else { return "Fn" }
        for value in layers[source] {
            if let (op, l) = table.decodeLayerOp(value), l == layer, op == .momentary || op == .tapToggle {
                return "Fn"
            }
            if let (l, _) = table.decodeLayerTap(value), l == layer { return keycodeLabel(value) }
        }
        return "Fn"
    }

    // MARK: - Lighting

    private func rebuildLightingLeaves() {
        var leaves: [MenuSection] = []
        for section in definition?.menus ?? [] {
            section.flattenLeaves(into: &leaves)
        }
        lightingLeaves = leaves
    }

    func visibleLightingLeaves() -> [MenuSection] {
        var result: [MenuSection] = []
        for leaf in lightingLeaves {
            guard case .leaf(_, _, _, _, _, _, _, let showIf) = leaf.kind else { continue }
            if let showIf, !evaluateShowIf(showIf, values: lightingValues) { continue }
            result.append(leaf)
        }
        return result
    }

    /// The definition's lighting-effect dropdown, if it has one (for the menu bar).
    var effectLeaf: MenuSection? {
        lightingLeaves.first { leaf in
            guard case .leaf(let label, let type, _, _, _, _, let options, _) = leaf.kind else { return false }
            return type == "dropdown" && options != nil && label.localizedCaseInsensitiveContains("effect")
        }
    }

    func refreshLighting() async {
        guard let api = protocolAPI else { return }
        for leaf in lightingLeaves {
            guard case .leaf(_, let type, let id, let channel, let command, _, _, _) = leaf.kind,
                  let id, let channel, let command else { continue }
            let length: Int
            switch type {
            case "color", "palette": length = 2
            default: length = 1
            }
            do {
                let value = try await api.getCustomMenuValue(channel: channel, command: command, expectedLength: length)
                if lightingValues[id] != value { lightingValues[id] = value }
            } catch {
                // Not fatal; leave value unset.
            }
        }
    }

    func setLightingValue(_ leaf: MenuSection, bytes: [UInt8]) {
        guard case .leaf(_, _, let id, let channel, let command, _, _, _) = leaf.kind,
              let id, let channel, let command,
              let api = protocolAPI else { return }
        lightingValues[id] = bytes
        rememberLighting(lightingValues)
        Task {
            do {
                try await api.setCustomMenuValue(channel: channel, command: command, values: bytes)
            } catch {
                statusMessage = "Lighting error: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Misc actions

    func resetKeymap() {
        guard let api = protocolAPI else { return }
        Task {
            do {
                try await api.resetEEPROM()
                await loadKeymap()
            } catch {
                keymapError = error.localizedDescription
            }
        }
    }
}
