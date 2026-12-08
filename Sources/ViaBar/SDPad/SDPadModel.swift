import Foundation
import SwiftUI

/// One plugged-in SIDE-KEYBOARD pad: its onboard profiles, key table and lighting.
@MainActor
final class SDPadModel: ObservableObject {
    enum Tab: String, CaseIterable {
        case keys = "Keys"
        case lighting = "Lighting"
        case profiles = "Profiles"
    }

    let id: String
    let connection: SDPadConnection
    var spec: SDPadSpec { connection.spec }

    @Published private(set) var info: SDPadInfo?
    @Published private(set) var entries: [SDPadKeyEntry] = []
    @Published private(set) var light: SDPadLight?
    @Published private(set) var keyColours: [SDPadRGB] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isSwitchingProfile = false
    @Published var statusMessage = ""
    @Published var selectedSlot: Int?
    @Published var tab: Tab = .keys
    @Published var profileNames: [String] = []
    /// Saved copies of the pad (all profiles + lighting) in the pad's folder.
    @Published var snapshots: [PadSnapshot] = []
    var snapshotFiles: [UUID: URL] = [:]
    /// Files in the folder that couldn't be read at the last reload.
    @Published var fileWarnings: [String] = []
    /// A backup or restore is running.
    @Published var isBusy = false

    /// This pad's folder in ~/.config/viabar/keyboards.
    let folder: DeviceFolder

    private var lightWrite: Task<Void, Never>?
    private var colourWrites: [Int: Task<Void, Never>] = [:]

    /// Delay before a lighting change is written, so dragging a slider or
    /// colour wheel produces one flash write instead of dozens.
    private let writeDelay: Duration = .milliseconds(450)

    init(connection: SDPadConnection) {
        self.connection = connection
        id = String(format: "pad-%04x-%04x-%08x", connection.vendorID, connection.productID, connection.locationID)
        folder = DeviceFolder(vendorID: connection.vendorID, productID: connection.productID,
                              name: connection.spec.name)
        reloadFiles()
    }

    var name: String { spec.name }
    var isConnected: Bool { !connection.isGone && info != nil }
    var profileCount: Int { info?.profileCount ?? 6 }
    var activeProfile: Int { info?.activeProfile ?? 0 }

    var detailLine: String {
        var parts = [spec.summary]
        if let info { parts.append("firmware v\(info.firmware)") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Loading

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            info = try SDPadInfo(reply: try await connection.request([SDPadCommand.deviceInfo]))
            entries = try await readEntries()
            light = try SDPadLight(reply: try await connection.request([SDPadCommand.readLight]))
            keyColours = try await readKeyColours()
            statusMessage = ""
            KeyLights.shared.refresh()
            NSLog("[ViaBar] pad loaded: %@, profile %d/%d, %d entries, light mode %d",
                  name, activeProfile + 1, profileCount, entries.count, Int(light?.mode ?? 0))
        } catch {
            statusMessage = error.localizedDescription
            NSLog("[ViaBar] pad load failed: %@", error.localizedDescription)
        }
    }

    func readEntries() async throws -> [SDPadKeyEntry] {
        let wanted = spec.entryCount * 4
        var bytes: [UInt8] = []
        var offset = 0
        while bytes.count < wanted {
            let reply = try await connection.request([SDPadCommand.readKeys, 0x3A,
                                                      UInt8(offset & 0xFF), UInt8(offset >> 8), 0x00, 0x00])
            guard reply.count >= 64 else { throw SDPadError.badReply("key table too short") }
            bytes += reply[8..<64]
            offset += 56
        }
        return stride(from: 0, to: wanted, by: 4).map { SDPadKeyEntry(bytes: Array(bytes[$0..<$0 + 4])) }
    }

    private func readKeyColours() async throws -> [SDPadRGB] {
        let wanted = spec.keyCount * 3
        var bytes: [UInt8] = []
        var offset = 0
        while bytes.count < wanted {
            let reply = try await connection.request([SDPadCommand.readKeyColours, 0x3A,
                                                      UInt8(offset & 0xFF), UInt8(offset >> 8)])
            guard reply.count >= 64 else { throw SDPadError.badReply("colour table too short") }
            bytes += reply[8..<64]
            offset += 56
        }
        return stride(from: 0, to: wanted, by: 3).map { SDPadRGB(r: bytes[$0], g: bytes[$0 + 1], b: bytes[$0 + 2]) }
    }

    // MARK: - Profiles (stored on the pad)

    func profileName(_ index: Int) -> String {
        if index < profileNames.count, !profileNames[index].isEmpty { return profileNames[index] }
        return "Profile \(index + 1)"
    }

    func renameProfile(_ index: Int, to name: String) {
        var names = profileNames
        while names.count < profileCount { names.append("") }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard index < names.count, names[index] != trimmed else { return }
        names[index] = trimmed
        profileNames = names
        saveState()
    }

    func selectProfile(_ index: Int) async {
        guard index != activeProfile || info == nil, !isSwitchingProfile, !isBusy else { return }
        isSwitchingProfile = true
        defer { isSwitchingProfile = false }
        do {
            _ = try await connection.request([SDPadCommand.selectProfile, UInt8(index)])
            info = try SDPadInfo(reply: try await connection.request([SDPadCommand.deviceInfo]))
            entries = try await readEntries()
            KeyLights.shared.refresh()
            selectedSlot = nil
            statusMessage = "Switched to \(profileName(index))"
        } catch {
            statusMessage = "Couldn't switch profile: \(error.localizedDescription)"
        }
    }

    // MARK: - Keys

    func entry(at slot: Int) -> SDPadKeyEntry {
        slot < entries.count ? entries[slot] : .disabled
    }

    func setEntry(_ entry: SDPadKeyEntry, at slot: Int) async {
        guard entry != self.entry(at: slot) else { return }
        do {
            try await writeEntry(entry, at: slot)
            if slot < entries.count { entries[slot] = entry }
            KeyLights.shared.refresh()
            statusMessage = "Saved to \(profileName(activeProfile))"
        } catch {
            statusMessage = "Couldn't set key: \(error.localizedDescription)"
        }
    }

    /// One flash write of a key-table entry in the active profile.
    func writeEntry(_ entry: SDPadKeyEntry, at slot: Int) async throws {
        _ = try await connection.request([SDPadCommand.writeKey, 0x07,
                                          UInt8((slot * 4) & 0xFF), UInt8((slot * 4) >> 8),
                                          0x00, 0x00, 0x00] + entry.bytes)
    }

    func writeKeyColour(_ c: SDPadRGB, at index: Int) async throws {
        _ = try await connection.request([SDPadCommand.writeKeyColour, 0x03,
                                          UInt8((index * 3) & 0xFF), UInt8((index * 3) >> 8),
                                          0x00, 0x00, 0x00, c.r, c.g, c.b])
    }

    func slotName(_ slot: Int) -> String {
        if slot < SDPadSpec.firstKnobSlot { return "Key \(slot + 1)" }
        let knob = (slot - SDPadSpec.firstKnobSlot) / 3
        let part = SDPadKnobPart(rawValue: (slot - SDPadSpec.firstKnobSlot) % 3) ?? .press
        let knobName = spec.knobs > 1 ? "Knob \(knob + 1)" : "Knob"
        return "\(knobName) — \(part.label.lowercased())"
    }

    // MARK: - Lighting

    /// Change lighting locally at once and write it to the pad after a short pause.
    func updateLight(_ change: (inout SDPadLight) -> Void) {
        guard var newLight = light else { return }
        change(&newLight)
        guard newLight != light else { return }
        light = newLight
        lightWrite?.cancel()
        lightWrite = Task { [weak self, writeDelay] in
            try? await Task.sleep(for: writeDelay)
            guard !Task.isCancelled, let self, let light = self.light else { return }
            do {
                _ = try await self.connection.request(light.requestPayload)
            } catch {
                self.statusMessage = "Lighting error: \(error.localizedDescription)"
            }
        }
    }

    func setMode(_ mode: SDPadLight.Mode) {
        updateLight { $0.mode = mode.rawValue }
    }

    func setKeyColour(_ colour: SDPadRGB, at index: Int) {
        guard index < keyColours.count, keyColours[index] != colour else { return }
        keyColours[index] = colour
        colourWrites[index]?.cancel()
        colourWrites[index] = Task { [weak self, writeDelay] in
            try? await Task.sleep(for: writeDelay)
            guard !Task.isCancelled, let self, index < self.keyColours.count else { return }
            let c = self.keyColours[index]
            do {
                try await self.writeKeyColour(c, at: index)
            } catch {
                self.statusMessage = "Colour error: \(error.localizedDescription)"
            }
        }
    }
}
