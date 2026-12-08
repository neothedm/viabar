import Foundation
import SwiftUI
import AppKit
import Combine

/// A device shown in the menu and window: a VIA keyboard or a SIDE-KEYBOARD pad.
enum AnyDevice: Identifiable {
    case via(VIADeviceModel)
    case pad(SDPadModel)

    var id: String {
        switch self {
        case .via(let m): return m.id
        case .pad(let p): return p.id
        }
    }

    @MainActor var name: String {
        switch self {
        case .via(let m): return m.deviceName
        case .pad(let p): return p.name
        }
    }

    @MainActor var isConnected: Bool {
        switch self {
        case .via(let m): return m.isConnected
        case .pad(let p): return p.isConnected
        }
    }

    var symbol: String {
        switch self {
        case .via: return "keyboard"
        case .pad: return "square.grid.3x2"
        }
    }
}

/// All devices the app knows about. VIA keyboards come from definition files;
/// pads are discovered over USB as they are plugged in.
@MainActor
final class DeviceHub: ObservableObject {
    @Published private(set) var keyboards: [VIADeviceModel] = []
    @Published private(set) var pads: [SDPadModel] = []
    @Published var selectedDeviceID: String?
    @Published var statusMessage = ""

    private let discovery = SDPadDiscovery()
    private var subscriptions: [String: AnyCancellable] = [:]
    private var openPanel: NSOpenPanel?
    private var watcher: FolderWatcher?
    /// Definition file contents per keyboard, to spot edits on disk.
    private var loadedDefinitions: [String: Data] = [:]
    /// Problems reading definition files at the last scan.
    @Published private(set) var definitionWarnings: [String] = []

    init() {
        ConfigMigration.run()
        AppConfig.load().save()
        loadDefinitions()
        observe("actions", ActionLibrary.shared.objectWillChange)
        watcher = FolderWatcher(url: ConfigPaths.root) { [weak self] in
            self?.reloadFromDisk()
        }
        KeyLights.shared.pads = { [weak self] in self?.pads ?? [] }
        discovery.onAdded = { [weak self] connection in self?.padAdded(connection) }
        discovery.onRemoved = { [weak self] connection in self?.padRemoved(connection) }
        discovery.start()
    }

    /// Connected devices first, keeping a stable order otherwise.
    var devices: [AnyDevice] {
        let all = keyboards.map(AnyDevice.via) + pads.map(AnyDevice.pad)
        return all.filter(\.isConnected) + all.filter { !$0.isConnected }
    }

    var anyConnected: Bool { devices.contains(where: \.isConnected) }

    func device(id: String?) -> AnyDevice? {
        guard let id else { return nil }
        return devices.first { $0.id == id }
    }

    /// The device the window shows: the selection, else the first connected one.
    var selectedDevice: AnyDevice? {
        device(id: selectedDeviceID) ?? devices.first
    }

    // MARK: - Change forwarding

    private func observe(_ id: String, _ publisher: ObservableObjectPublisher) {
        subscriptions[id] = publisher.sink { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }
    }

    /// Every file problem across devices, for the window's warning banner.
    var fileWarnings: [String] {
        definitionWarnings + keyboards.flatMap(\.fileWarnings) + pads.flatMap(\.fileWarnings)
            + ActionLibrary.shared.fileWarnings
    }

    // MARK: - VIA definitions

    nonisolated static var bundledDefinitionURL: URL? {
        Bundle.main.url(forResource: "Epomaker_Split70", withExtension: "json")
    }

    /// Definition files: the built-in ones, then `keyboards/*/definition.json`,
    /// which replace a built-in one for the same keyboard.
    private func definitionFiles() -> [URL] {
        var urls: [URL] = []
        if let bundled = Self.bundledDefinitionURL { urls.append(bundled) }
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: ConfigPaths.keyboardsDirectory, includingPropertiesForKeys: nil)) ?? []
        urls += folders.filter(\.hasDirectoryPath)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { $0.appendingPathComponent("definition.json") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        return urls
    }

    private func loadDefinitions() {
        var warnings: [String] = []
        var wanted: [String: (url: URL, data: Data, definition: KeyboardDefinition)] = [:]
        for url in definitionFiles() {
            do {
                let data = try Data(contentsOf: url)
                let definition = try KeyboardDefinition.load(data: data)
                let id = String(format: "via-%04x-%04x", definition.vendorID, definition.productID)
                wanted[id] = (url, data, definition)  // later (user) files win
            } catch {
                warnings.append("Skipped \(relativePath(url)): \(JSONFile.describe(error))")
            }
        }
        if definitionWarnings != warnings { definitionWarnings = warnings }

        for (id, entry) in wanted.sorted(by: { $0.key < $1.key }) where loadedDefinitions[id] != entry.data {
            addKeyboard(entry.definition, url: entry.url, data: entry.data)
        }
        // A keyboard whose only definition file was deleted.
        for model in keyboards where wanted[model.id] == nil {
            model.stop()
            keyboards.removeAll { $0 === model }
            loadedDefinitions[model.id] = nil
            subscriptions[model.id] = nil
        }
    }

    @discardableResult
    private func addKeyboard(_ definition: KeyboardDefinition, url: URL, data: Data) -> VIADeviceModel {
        let model = VIADeviceModel(definition: definition, url: url)
        if let index = keyboards.firstIndex(where: { $0.id == model.id }) {
            keyboards[index].stop()
            keyboards[index] = model
        } else {
            keyboards.append(model)
        }
        loadedDefinitions[model.id] = data
        observe(model.id, model.objectWillChange)
        return model
    }

    /// Something changed under ~/.config/viabar: pick up edits made outside the app.
    func reloadFromDisk() {
        loadDefinitions()
        keyboards.forEach { $0.reloadFiles() }
        pads.forEach { $0.reloadFiles() }
        ActionLibrary.shared.reload()
    }

    func revealConfigFolder(_ url: URL = ConfigPaths.root) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Pick a VIA definition JSON, copy it into Application Support and add the keyboard.
    func importDefinition() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "Choose a VIA keyboard definition JSON"
        panel.title = "Add VIA Keyboard"
        openPanel = panel // keep it alive while shown
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard let self else { return }
            self.openPanel = nil
            guard response == .OK, let source = panel.url else { return }
            do {
                // Validate, then copy into the keyboard's folder as definition.json.
                let data = try Data(contentsOf: source)
                let definition = try KeyboardDefinition.load(data: data)
                let folder = DeviceFolder(vendorID: definition.vendorID, productID: definition.productID,
                                          name: definition.name)
                try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
                try data.write(to: folder.definitionFile, options: .atomic)
                let model = self.addKeyboard(definition, url: folder.definitionFile, data: data)
                self.selectedDeviceID = model.id
                self.statusMessage = "Added \(model.deviceName)"
            } catch {
                self.statusMessage = "Couldn't add definition: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Pads

    private func padAdded(_ connection: SDPadConnection) {
        let model = SDPadModel(connection: connection)
        pads.append(model)
        observe(model.id, model.objectWillChange)
        Task { await model.load() }
    }

    private func padRemoved(_ connection: SDPadConnection) {
        guard let model = pads.first(where: { $0.connection === connection }) else { return }
        pads.removeAll { $0 === model }
        subscriptions[model.id] = nil
    }

    // MARK: - Navigation

    func show(_ device: AnyDevice) {
        selectedDeviceID = device.id
    }
}
