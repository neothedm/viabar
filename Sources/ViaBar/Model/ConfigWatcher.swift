import Foundation
import CoreServices

/// Calls `onChange` on the main thread when anything under `url` changes
/// (FSEvents, coalesced over half a second).
@MainActor
final class FolderWatcher {
    nonisolated(unsafe) private var stream: FSEventStreamRef?
    private let onChange: @MainActor () -> Void

    init(url: URL, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.onChange() }
        }
        guard let stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context,
                                               [url.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents
                                                                        | kFSEventStreamCreateFlagNoDefer))
        else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}

/// Moves data from the earlier storage (Application Support + UserDefaults)
/// into ~/.config/viabar. Safe to run on every launch: it only acts on what's left.
enum ConfigMigration {
    private static var oldDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ViaBar", isDirectory: true)
    }

    static func run() {
        let fm = FileManager.default
        let defaults = UserDefaults.standard
        guard let old = oldDirectory else { return }

        // Keyboard names by USB ID, from the definitions we know about.
        var names: [Int: String] = [:]
        func key(_ vid: Int, _ pid: Int) -> Int { vid << 16 | pid }
        var definitionFiles: [URL] = []
        if let bundled = DeviceHub.bundledDefinitionURL { definitionFiles.append(bundled) }
        let oldDefinitions = old.appendingPathComponent("definitions", isDirectory: true)
        let imported = ((try? fm.contentsOfDirectory(at: oldDefinitions, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "json" }
        definitionFiles += imported
        for url in definitionFiles {
            guard let data = try? Data(contentsOf: url),
                  let definition = try? KeyboardDefinition.load(data: data) else { continue }
            names[key(definition.vendorID, definition.productID)] = definition.name
            if imported.contains(url) {
                // Imported definitions move into their keyboard's folder.
                let folder = DeviceFolder(vendorID: definition.vendorID, productID: definition.productID,
                                          name: definition.name)
                if !fm.fileExists(atPath: folder.definitionFile.path) {
                    try? fm.createDirectory(at: folder.url, withIntermediateDirectories: true)
                    try? data.write(to: folder.definitionFile, options: .atomic)
                }
            }
        }
        if !imported.isEmpty {
            try? fm.moveItem(at: oldDefinitions, to: old.appendingPathComponent("definitions.migrated"))
        }

        // profiles.json → keyboards/<id>/profiles/<name>.json
        let oldProfiles = old.appendingPathComponent("profiles.json")
        if fm.fileExists(atPath: oldProfiles.path) {
            do {
                let profiles = try JSONFile.read([KeyboardProfile].self, from: oldProfiles)
                for profile in profiles {
                    let folder = DeviceFolder(vendorID: profile.vendorID, productID: profile.productID,
                                              name: names[key(profile.vendorID, profile.productID)] ?? "keyboard")
                    let existing = folder.loadProfiles(KeyboardProfile.self, warn: { _ in })
                    guard !existing.contains(where: { $0.profile.id == profile.id }) else { continue }
                    let url = folder.profileFile(for: profile.name, keeping: nil, taken: [])
                    try JSONFile.write(profile, to: url)
                }
                try fm.moveItem(at: oldProfiles, to: old.appendingPathComponent("profiles.json.migrated"))
                NSLog("[ViaBar] migrated %d profiles to %@", profiles.count, ConfigPaths.root.path)
            } catch {
                NSLog("[ViaBar] profile migration failed: %@", error.localizedDescription)
            }
        }

        // UserDefaults → keyboard.json
        for (defaultsKey, value) in defaults.dictionaryRepresentation() {
            if defaultsKey.range(of: #"^(activeProfileID|customKeycodeBase)\.via-[0-9a-f]{4}-[0-9a-f]{4}$"#,
                                 options: .regularExpression) != nil {
                let parts = defaultsKey.split(separator: ".")
                let ids = parts[1].split(separator: "-")
                guard let vid = Int(ids[1], radix: 16), let pid = Int(ids[2], radix: 16) else { continue }
                let folder = DeviceFolder(vendorID: vid, productID: pid, name: names[key(vid, pid)] ?? "keyboard")
                var state = folder.loadState { _ in }
                if parts[0] == "activeProfileID", let text = value as? String, state.activeProfileID == nil {
                    state.activeProfileID = UUID(uuidString: text)
                }
                if parts[0] == "customKeycodeBase", let number = value as? Int, state.customKeycodeBase == nil,
                   number != Int(KeycodeCatalog.defaultCustomKeycodeBase) {
                    state.customKeycodeBase = number
                }
                folder.saveState(state)
                defaults.removeObject(forKey: defaultsKey)
            } else if defaultsKey.hasPrefix("padProfileNames."), let list = value as? [String] {
                let ids = defaultsKey.dropFirst("padProfileNames.".count).split(separator: "-")
                guard ids.count == 2, let vid = Int(ids[0], radix: 16), let pid = Int(ids[1], radix: 16) else { continue }
                let name = SDPadCatalog.spec(vendorID: vid, productID: pid)?.name ?? "pad"
                let folder = DeviceFolder(vendorID: vid, productID: pid, name: name)
                var state = folder.loadState { _ in }
                if state.onboardProfileNames == nil, list.contains(where: { !$0.isEmpty }) {
                    state.onboardProfileNames = list
                    folder.saveState(state)
                }
                defaults.removeObject(forKey: defaultsKey)
            }
        }
        // Pre-multi-device global keys.
        defaults.removeObject(forKey: "activeProfileID")
        defaults.removeObject(forKey: "customKeycodeBase")
    }
}
