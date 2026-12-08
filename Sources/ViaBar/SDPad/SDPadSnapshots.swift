import Foundation
import AppKit

/// A saved copy of everything on a pad: the key table of each onboard profile,
/// the lighting and the per-key colours. Stored as `profiles/<name>.json` in
/// the pad's folder; restoring writes it back to the pad.
///
/// Key entries are 4 bytes written as hex ("20 00 04 00") and colours as
/// "#RRGGBB", so the file stays readable. The pad's macro table is shared by
/// all profiles and is not included.
struct PadSnapshot: Codable, Identifiable, Equatable {
    struct OnboardProfile: Codable, Equatable {
        var name: String?
        var keys: [String]
    }

    var id = UUID()
    var name: String
    var vendorID: Int
    var productID: Int
    var firmware: Int?
    var updatedAt: Date
    var profiles: [OnboardProfile]
    var lighting: SDPadLight?
    var keyColours: [String]?

    enum CodingKeys: String, CodingKey {
        case id, name, vendorID, productID, firmware, updatedAt, profiles, lighting, keyColours
    }

    init(name: String, vendorID: Int, productID: Int, firmware: Int?, profiles: [OnboardProfile],
         lighting: SDPadLight?, keyColours: [String]?) {
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.firmware = firmware
        self.updatedAt = Date()
        self.profiles = profiles
        self.lighting = lighting
        self.keyColours = keyColours
    }

    /// Only `profiles` is required, so a hand-written or copied file still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try c.decode([OnboardProfile].self, forKey: .profiles)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        vendorID = try c.decodeIfPresent(Int.self, forKey: .vendorID) ?? 0
        productID = try c.decodeIfPresent(Int.self, forKey: .productID) ?? 0
        firmware = try c.decodeIfPresent(Int.self, forKey: .firmware)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        lighting = try c.decodeIfPresent(SDPadLight.self, forKey: .lighting)
        keyColours = try c.decodeIfPresent([String].self, forKey: .keyColours)
    }

    // MARK: Text forms

    static func hex(_ entry: SDPadKeyEntry) -> String {
        entry.bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    static func entry(_ text: String) -> SDPadKeyEntry? {
        let digits = text.filter(\.isHexDigit)
        guard digits.count == 8 else { return nil }
        var bytes: [UInt8] = []
        var index = digits.startIndex
        for _ in 0..<4 {
            let next = digits.index(index, offsetBy: 2)
            guard let byte = UInt8(digits[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return SDPadKeyEntry(bytes: bytes)
    }

    static func hex(_ colour: SDPadRGB) -> String {
        String(format: "#%02X%02X%02X", colour.r, colour.g, colour.b)
    }

    static func colour(_ text: String) -> SDPadRGB? {
        let digits = text.filter(\.isHexDigit)
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return SDPadRGB(r: UInt8(value >> 16 & 0xFF), g: UInt8(value >> 8 & 0xFF), b: UInt8(value & 0xFF))
    }

    /// Problems that would stop a restore, e.g. a mistyped key entry.
    func validationError(entryCount: Int) -> String? {
        for (p, profile) in profiles.enumerated() {
            if profile.keys.count != entryCount {
                return "profile \(p + 1) has \(profile.keys.count) key entries; this pad needs \(entryCount)"
            }
            if let bad = profile.keys.firstIndex(where: { PadSnapshot.entry($0) == nil }) {
                return "profile \(p + 1), entry \(bad + 1) isn't 4 hex bytes: “\(profile.keys[bad])”"
            }
        }
        if let bad = keyColours?.first(where: { PadSnapshot.colour($0) == nil }) {
            return "key colour “\(bad)” isn't #RRGGBB"
        }
        return nil
    }
}

extension SDPadModel {
    // MARK: - Files

    /// Re-read keyboard.json and profiles/ from the pad's folder.
    func reloadFiles() {
        var warnings: [String] = []
        let state = folder.loadState { warnings.append($0) }
        let names = state.onboardProfileNames ?? []
        if profileNames != names { profileNames = names }

        var loaded: [PadSnapshot] = []
        var files: [UUID: URL] = [:]
        let found = folder.loadProfiles(PadSnapshot.self, warn: { warnings.append($0) })
        let owners = DeviceFolder.idOwners(found, id: \.id)
        for (url, file) in found {
            var snapshot = file
            if snapshot.name.isEmpty { snapshot.name = url.deletingPathExtension().lastPathComponent }
            snapshot.vendorID = connection.vendorID
            snapshot.productID = connection.productID
            if owners[snapshot.id] != url || files[snapshot.id] != nil { snapshot.id = UUID() }
            files[snapshot.id] = url
            loaded.append(snapshot)
            try? JSONFile.write(snapshot, to: url)  // adds a missing id; no-op if unchanged
        }
        if snapshots != loaded { snapshots = loaded }
        snapshotFiles = files
        if fileWarnings != warnings { fileWarnings = warnings }
    }

    func saveState() {
        var state = folder.loadState { _ in }
        state.name = name
        state.onboardProfileNames = profileNames.contains(where: { !$0.isEmpty }) ? profileNames : nil
        folder.saveState(state)
    }

    private func store(_ snapshot: PadSnapshot) {
        let current = snapshotFiles[snapshot.id]
        let others = snapshotFiles.filter { $0.key != snapshot.id }.map(\.value)
        let url = folder.profileFile(for: snapshot.name, keeping: current, taken: others)
        do {
            try JSONFile.write(snapshot, to: url)
            if let current, current.standardizedFileURL != url.standardizedFileURL {
                try? FileManager.default.removeItem(at: current)
            }
            snapshotFiles[snapshot.id] = url
        } catch {
            statusMessage = "Couldn't save “\(snapshot.name)”: \(error.localizedDescription)"
        }
    }

    // MARK: - Save

    /// Read every onboard profile, then return to the one that was active.
    /// The pad blinks key 1 on each switch.
    private func readAllProfiles() async throws -> [PadSnapshot.OnboardProfile] {
        let original = activeProfile
        var result: [PadSnapshot.OnboardProfile] = []
        do {
            for index in 0..<profileCount {
                _ = try await connection.request([SDPadCommand.selectProfile, UInt8(index)])
                let keys = try await readEntries()
                let name = index < profileNames.count && !profileNames[index].isEmpty ? profileNames[index] : nil
                result.append(.init(name: name, keys: keys.map(PadSnapshot.hex)))
            }
        } catch {
            _ = try? await connection.request([SDPadCommand.selectProfile, UInt8(original)])
            throw error
        }
        _ = try await connection.request([SDPadCommand.selectProfile, UInt8(original)])
        return result
    }

    @discardableResult
    func saveSnapshot(named name: String, replacing id: UUID? = nil) async -> PadSnapshot? {
        guard isConnected, !isBusy else { return nil }
        isBusy = true
        defer { isBusy = false }
        statusMessage = "Reading all \(profileCount) profiles from the pad…"
        do {
            let profiles = try await readAllProfiles()
            var snapshot = PadSnapshot(name: name, vendorID: connection.vendorID, productID: connection.productID,
                                       firmware: info?.firmware, profiles: profiles, lighting: light,
                                       keyColours: keyColours.map(PadSnapshot.hex))
            if let id, let old = snapshots.first(where: { $0.id == id }) {
                snapshot.id = id
                snapshot.name = old.name
            }
            if let index = snapshots.firstIndex(where: { $0.id == snapshot.id }) {
                snapshots[index] = snapshot
            } else {
                snapshots.append(snapshot)
            }
            store(snapshot)
            statusMessage = "Saved “\(snapshot.name)”"
            return snapshot
        } catch {
            statusMessage = "Couldn't read the pad: \(error.localizedDescription)"
            return nil
        }
    }

    func renameSnapshot(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = snapshots.firstIndex(where: { $0.id == id }),
              snapshots[index].name != trimmed else { return }
        snapshots[index].name = trimmed
        store(snapshots[index])
    }

    func deleteSnapshot(_ id: UUID) {
        snapshots.removeAll { $0.id == id }
        if let url = snapshotFiles.removeValue(forKey: id) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Restore

    /// Write a snapshot back to the pad. Only entries that differ are written,
    /// since each write is a flash write.
    func restoreSnapshot(_ snapshot: PadSnapshot) async {
        guard isConnected, !isBusy else { return }
        if let problem = snapshot.validationError(entryCount: spec.entryCount) {
            statusMessage = "Can't restore “\(snapshot.name)”: \(problem)"
            return
        }
        isBusy = true
        defer { isBusy = false }
        let original = activeProfile
        var written = 0
        do {
            for (index, profile) in snapshot.profiles.prefix(profileCount).enumerated() {
                statusMessage = "Restoring profile \(index + 1) of \(min(snapshot.profiles.count, profileCount))…"
                _ = try await connection.request([SDPadCommand.selectProfile, UInt8(index)])
                let current = try await readEntries()
                for (slot, text) in profile.keys.enumerated() {
                    guard let entry = PadSnapshot.entry(text), slot >= current.count || current[slot] != entry
                    else { continue }
                    try await writeEntry(entry, at: slot)
                    written += 1
                }
            }
            _ = try await connection.request([SDPadCommand.selectProfile, UInt8(original)])

            if let lighting = snapshot.lighting, lighting != light {
                _ = try await connection.request(lighting.requestPayload)
                written += 1
            }
            for (index, text) in (snapshot.keyColours ?? []).enumerated() where index < keyColours.count {
                guard let colour = PadSnapshot.colour(text), colour != keyColours[index] else { continue }
                try await writeKeyColour(colour, at: index)
                written += 1
            }

            var names = profileNames
            for (index, profile) in snapshot.profiles.prefix(profileCount).enumerated() {
                while names.count <= index { names.append("") }
                names[index] = profile.name ?? ""
            }
            if names != profileNames {
                profileNames = names
                saveState()
            }

            await load()
            statusMessage = written == 0 ? "“\(snapshot.name)” already matches the pad"
                : "Restored “\(snapshot.name)” (\(written) change\(written == 1 ? "" : "s") written)"
        } catch {
            _ = try? await connection.request([SDPadCommand.selectProfile, UInt8(original)])
            await load()
            statusMessage = "Restore stopped after \(written) change\(written == 1 ? "" : "s"): \(error.localizedDescription)"
        }
    }

    // MARK: - Prompt

    func promptSaveSnapshot() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Save Pad Backup"
            alert.informativeText = "Saves all \(self.profileCount) profiles stored on the pad, plus its lighting, to a file on this Mac. The pad switches through each profile while reading (key 1 blinks)."
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            field.stringValue = "Backup \(self.snapshots.count + 1)"
            alert.accessoryView = field
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { await self.saveSnapshot(named: name.isEmpty ? "Backup \(self.snapshots.count + 1)" : name) }
        }
    }
}
