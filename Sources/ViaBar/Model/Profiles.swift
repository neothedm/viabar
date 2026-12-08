import Foundation
import AppKit

/// A saved snapshot of the keyboard's full keymap (all layers) and lighting
/// settings, stored as `profiles/<name>.json` in the keyboard's folder.
/// VIA firmware has no onboard profiles, so applying one writes the snapshot
/// back to the keyboard.
struct KeyboardProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var vendorID: Int
    var productID: Int
    var layers: [[UInt16]]
    var lighting: [String: [UInt8]]
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id, name, vendorID, productID, layers, lighting, updatedAt
    }

    init(id: UUID = UUID(), name: String, vendorID: Int, productID: Int,
         layers: [[UInt16]], lighting: [String: [UInt8]], updatedAt: Date) {
        self.id = id
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.layers = layers
        self.lighting = lighting
        self.updatedAt = updatedAt
    }

    /// Only `layers` is required, so a hand-written or copied file still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        layers = try c.decode([[UInt16]].self, forKey: .layers)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        vendorID = try c.decodeIfPresent(Int.self, forKey: .vendorID) ?? 0
        productID = try c.decodeIfPresent(Int.self, forKey: .productID) ?? 0
        lighting = try c.decodeIfPresent([String: [UInt8]].self, forKey: .lighting) ?? [:]
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }
}

// MARK: - Files

extension VIADeviceModel {
    /// Re-read keyboard.json and profiles/ from the keyboard's folder.
    func reloadFiles() {
        var warnings: [String] = []
        let state = folder.loadState { warnings.append($0) }

        var loaded: [KeyboardProfile] = []
        var files: [UUID: URL] = [:]
        let found = folder.loadProfiles(KeyboardProfile.self, warn: { warnings.append($0) })
        let owners = DeviceFolder.idOwners(found, id: \.id)
        for (url, file) in found {
            var profile = file
            if profile.name.isEmpty { profile.name = url.deletingPathExtension().lastPathComponent }
            profile.vendorID = vendorID
            profile.productID = productID
            if owners[profile.id] != url || files[profile.id] != nil {
                // A copied file kept its ID: give the copy its own.
                profile.id = UUID()
            }
            files[profile.id] = url
            loaded.append(profile)
            writeProfileFile(profile, to: url)  // adds a missing id; no-op if unchanged
        }

        isReloadingFiles = true
        defer { isReloadingFiles = false }
        if profiles != loaded { profiles = loaded }
        profileFiles = files
        let base = state.customKeycodeBase.map { UInt16(truncatingIfNeeded: $0) }
            ?? KeycodeCatalog.defaultCustomKeycodeBase
        if customKeycodeBase != base { customKeycodeBase = base }
        let active = state.activeProfileID.flatMap { id in loaded.contains { $0.id == id } ? id : nil }
        if activeProfileID != active { activeProfileID = active }
        if fileWarnings != warnings { fileWarnings = warnings }
    }

    /// Write keyboard.json from the current state (skipped while reloading it).
    func saveState() {
        guard !isReloadingFiles else { return }
        var state = folder.loadState { _ in }
        state.name = definition?.name ?? state.name
        state.activeProfileID = activeProfileID
        state.customKeycodeBase = customKeycodeBase == KeycodeCatalog.defaultCustomKeycodeBase
            ? nil : Int(customKeycodeBase)
        if !rememberedLighting.isEmpty { state.lighting = rememberedLighting }
        folder.saveState(state)
    }

    private func writeProfileFile(_ profile: KeyboardProfile, to url: URL) {
        do {
            try JSONFile.write(profile, to: url)
        } catch {
            statusMessage = "Couldn't save “\(profile.name)”: \(error.localizedDescription)"
        }
    }

    /// Save a profile to its file, renaming the file when the profile was renamed.
    func storeProfile(_ profile: KeyboardProfile) {
        let current = profileFiles[profile.id]
        let others = profileFiles.filter { $0.key != profile.id }.map(\.value)
        let url = folder.profileFile(for: profile.name, keeping: current, taken: others)
        writeProfileFile(profile, to: url)
        if let current, current.standardizedFileURL != url.standardizedFileURL {
            try? FileManager.default.removeItem(at: current)
        }
        profileFiles[profile.id] = url
    }

    func removeProfileFile(_ id: UUID) {
        if let url = profileFiles.removeValue(forKey: id) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

extension VIADeviceModel {
    /// Profiles saved for the keyboard described by the loaded definition.
    var keyboardProfiles: [KeyboardProfile] {
        guard let def = definition else { return profiles }
        return profiles.filter { $0.vendorID == def.vendorID && $0.productID == def.productID }
    }

    var activeProfile: KeyboardProfile? {
        profiles.first { $0.id == activeProfileID }
    }

    /// True when there is a live keymap to snapshot.
    var canSnapshot: Bool {
        isConnected && !layers.isEmpty && definition != nil
    }

    // MARK: - Create / update / delete

    @discardableResult
    func saveCurrentAsProfile(named name: String) -> KeyboardProfile? {
        guard canSnapshot, let def = definition else { return nil }
        let profile = KeyboardProfile(name: name,
                                      vendorID: def.vendorID,
                                      productID: def.productID,
                                      layers: layers,
                                      lighting: lightingValues,
                                      updatedAt: Date())
        profiles.append(profile)
        storeProfile(profile)
        activeProfileID = profile.id
        statusMessage = "Saved profile “\(name)”"
        return profile
    }

    func updateProfileFromCurrent(_ id: UUID) {
        guard canSnapshot, let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].layers = layers
        profiles[index].lighting = lightingValues
        profiles[index].updatedAt = Date()
        storeProfile(profiles[index])
        activeProfileID = id
        statusMessage = "Updated profile “\(profiles[index].name)”"
    }

    func renameProfile(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = profiles.firstIndex(where: { $0.id == id }),
              profiles[index].name != trimmed else { return }
        profiles[index].name = trimmed
        profiles[index].updatedAt = Date()
        storeProfile(profiles[index])
    }

    func deleteProfile(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        removeProfileFile(id)
        if activeProfileID == id { activeProfileID = nil }
    }

    // MARK: - Apply

    /// Write a profile's keymap and lighting to the keyboard.
    func applyProfile(_ profile: KeyboardProfile) async {
        guard let api = protocolAPI, let def = definition, isConnected else {
            statusMessage = "Connect the keyboard to apply a profile."
            return
        }
        let layerSize = def.matrixRows * def.matrixCols
        guard profile.layers.count == layerCount,
              profile.layers.allSatisfy({ $0.count == layerSize }) else {
            statusMessage = "Profile “\(profile.name)” doesn't match this keyboard's layout."
            return
        }
        guard !isApplyingProfile else { return }
        isApplyingProfile = true
        defer { isApplyingProfile = false }
        statusMessage = "Applying “\(profile.name)”…"

        do {
            try await api.writeKeymap(profile.layers)
            layers = profile.layers

            for leaf in lightingLeaves {
                guard case .leaf(_, _, let id, let channel, let command, _, _, _) = leaf.kind,
                      let id, let channel, let command,
                      let bytes = profile.lighting[id],
                      lightingValues[id] != bytes else { continue }
                try await api.setCustomMenuValue(channel: channel, command: command, values: bytes)
                lightingValues[id] = bytes
            }

            activeProfileID = profile.id
            rememberLighting(lightingValues)
            statusMessage = "Applied profile “\(profile.name)”"
        } catch {
            statusMessage = "Couldn't apply “\(profile.name)”: \(error.localizedDescription)"
            // The keyboard may be partly written; re-read what it actually holds.
            await loadKeymap()
            await refreshLighting()
        }
    }

    // MARK: - Prompts

    /// Ask for a name, then save the current keymap and lighting as a new profile.
    func promptSaveProfile() {
        // Defer so a menu that triggered this has finished closing.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)

            let alert = NSAlert()
            alert.messageText = "Save Profile"
            alert.informativeText = "Saves the keyboard's current keymap (all layers) and lighting settings."
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            field.stringValue = "Profile \(self.keyboardProfiles.count + 1)"
            alert.accessoryView = field
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field

            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            self.saveCurrentAsProfile(named: name.isEmpty ? "Profile \(self.keyboardProfiles.count + 1)" : name)
        }
    }
}
