import Foundation

/// On-disk layout, under `~/.config/viabar` (or `$XDG_CONFIG_HOME/viabar`):
///
///     config.json                         app-wide settings
///     keyboards/
///       342d-e491-epomaker-split-70/
///         keyboard.json                   per-device state
///         definition.json                 optional VIA definition (overrides the built-in one)
///         profiles/<name>.json            saved profiles
///
/// A device folder is found by its `vvvv-pppp` prefix (USB vendor and product
/// ID), so the name part can be renamed freely.
enum ConfigPaths {
    static var root: URL {
        if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("viabar", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/viabar", isDirectory: true)
    }

    static var configFile: URL { root.appendingPathComponent("config.json") }
    static var keyboardsDirectory: URL { root.appendingPathComponent("keyboards", isDirectory: true) }

    static func idPrefix(vendorID: Int, productID: Int) -> String {
        String(format: "%04x-%04x", vendorID, productID)
    }

    /// The device's folder: an existing one with a matching ID prefix, else a new name.
    static func deviceDirectory(vendorID: Int, productID: Int, name: String) -> URL {
        let prefix = idPrefix(vendorID: vendorID, productID: productID)
        let existing = (try? FileManager.default.contentsOfDirectory(
            at: keyboardsDirectory, includingPropertiesForKeys: [.isDirectoryKey]))?
            .filter { $0.hasDirectoryPath }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .first { $0.lastPathComponent == prefix || $0.lastPathComponent.hasPrefix(prefix + "-") }
        if let existing { return existing }
        let slug = slug(name)
        return keyboardsDirectory.appendingPathComponent(slug.isEmpty ? prefix : "\(prefix)-\(slug)",
                                                         isDirectory: true)
    }

    /// Lower-case, hyphenated, filename-safe form of a name: "Epomaker Split 70" → "epomaker-split-70".
    static func slug(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        var result = ""
        var lastWasHyphen = true
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar), scalar.isASCII {
                result.unicodeScalars.append(scalar)
                lastWasHyphen = false
            } else if !lastWasHyphen {
                result.append("-")
                lastWasHyphen = true
            }
        }
        while result.hasSuffix("-") { result.removeLast() }
        return String(result.prefix(60))
    }
}

/// Reading and writing the JSON files: pretty-printed, sorted keys, ISO 8601 dates.
enum JSONFile {
    static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(contentsOf: url))
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value) + Data("\n".utf8)
    }

    /// Write only when the contents change, so the file watcher isn't woken for nothing.
    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try encode(value)
        if let existing = try? Data(contentsOf: url), existing == data { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// A short description of why a file couldn't be read, for warnings.
    static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.dataCorrupted(let context):
            return "invalid JSON (\(context.debugDescription))"
        case DecodingError.keyNotFound(let key, _):
            return "missing “\(key.stringValue)”"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return "wrong value at “\(path)”"
        default:
            return error.localizedDescription
        }
    }
}

/// `config.json`: app-wide settings.
struct AppConfig: Codable, Equatable {
    var version = 1

    static func load() -> AppConfig {
        (try? JSONFile.read(AppConfig.self, from: ConfigPaths.configFile)) ?? AppConfig()
    }

    func save() {
        try? JSONFile.write(self, to: ConfigPaths.configFile)
    }
}

/// `keyboard.json`: per-device state. Identity fields make the folder self-describing.
struct DeviceState: Codable, Equatable {
    var name: String
    var vendorID: Int
    var productID: Int
    /// VIA keyboards: the profile last applied or saved.
    var activeProfileID: UUID?
    /// VIA keyboards on old firmware: where custom keycodes start.
    var customKeycodeBase: Int?
    /// VIA keyboards: the lighting last set (by ViaBar or on the keyboard), put
    /// back when the keyboard restarts with something else.
    var lighting: [String: [UInt8]]?
    /// Pads: names for the profiles stored on the pad.
    var onboardProfileNames: [String]?

    enum CodingKeys: String, CodingKey {
        case name, vendorID, productID, activeProfileID, customKeycodeBase, onboardProfileNames, lighting
    }

    init(name: String, vendorID: Int, productID: Int) {
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
    }

    // Tolerate hand-written files that leave out the identity fields.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        vendorID = try c.decodeIfPresent(Int.self, forKey: .vendorID) ?? 0
        productID = try c.decodeIfPresent(Int.self, forKey: .productID) ?? 0
        activeProfileID = try c.decodeIfPresent(UUID.self, forKey: .activeProfileID)
        customKeycodeBase = try c.decodeIfPresent(Int.self, forKey: .customKeycodeBase)
        onboardProfileNames = try c.decodeIfPresent([String].self, forKey: .onboardProfileNames)
        lighting = try c.decodeIfPresent([String: [UInt8]].self, forKey: .lighting)
    }
}

/// One device's folder.
struct DeviceFolder {
    let url: URL
    let name: String
    let vendorID: Int
    let productID: Int

    init(vendorID: Int, productID: Int, name: String) {
        self.vendorID = vendorID
        self.productID = productID
        self.name = name
        url = ConfigPaths.deviceDirectory(vendorID: vendorID, productID: productID, name: name)
    }

    var stateFile: URL { url.appendingPathComponent("keyboard.json") }
    var definitionFile: URL { url.appendingPathComponent("definition.json") }
    var profilesDirectory: URL { url.appendingPathComponent("profiles", isDirectory: true) }

    /// The saved state; a broken file is reported and treated as empty.
    func loadState(warn: (String) -> Void) -> DeviceState {
        let fresh = DeviceState(name: name, vendorID: vendorID, productID: productID)
        guard FileManager.default.fileExists(atPath: stateFile.path) else { return fresh }
        do {
            var state = try JSONFile.read(DeviceState.self, from: stateFile)
            if state.name.isEmpty { state.name = name }
            state.vendorID = vendorID
            state.productID = productID
            return state
        } catch {
            warn("Skipped \(relativePath(stateFile)): \(JSONFile.describe(error))")
            return fresh
        }
    }

    func saveState(_ state: DeviceState) {
        do {
            try JSONFile.write(state, to: stateFile)
        } catch {
            NSLog("[ViaBar] couldn't save %@: %@", stateFile.path, error.localizedDescription)
        }
    }

    var profiles: JSONDirectory { JSONDirectory(url: profilesDirectory, fallbackName: "profile") }

    func loadProfiles<P: Decodable>(_ type: P.Type, warn: (String) -> Void) -> [(url: URL, profile: P)] {
        profiles.load(type, warn: warn)
    }

    static func idOwners<P>(_ files: [(url: URL, profile: P)], id: (P) -> UUID) -> [UUID: URL] {
        JSONDirectory.idOwners(files, id: id)
    }

    func profileFile(for name: String, keeping current: URL?, taken: [URL]) -> URL {
        profiles.file(for: name, keeping: current, taken: taken)
    }
}

/// A folder of JSON files, one item per file, named after the item.
struct JSONDirectory {
    let url: URL
    var fallbackName = "item"

    /// Every readable file, with its URL. Broken files are reported and skipped.
    func load<P: Decodable>(_ type: P.Type, warn: (String) -> Void) -> [(url: URL, profile: P)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { file in
                do {
                    return (file, try JSONFile.read(type, from: file))
                } catch {
                    warn("Skipped \(relativePath(file)): \(JSONFile.describe(error))")
                    return nil
                }
            }
    }

    /// When copied files share an ID, the oldest file keeps it; returns which URL owns each ID.
    static func idOwners<P>(_ files: [(url: URL, profile: P)], id: (P) -> UUID) -> [UUID: URL] {
        func created(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantFuture
        }
        var owners: [UUID: URL] = [:]
        for file in files {
            let key = id(file.profile)
            if let current = owners[key], created(current) <= created(file.url) { continue }
            owners[key] = file.url
        }
        return owners
    }

    /// A file URL for an item name, avoiding other items' files.
    func file(for name: String, keeping current: URL?, taken: [URL]) -> URL {
        let base = ConfigPaths.slug(name).isEmpty ? fallbackName : ConfigPaths.slug(name)
        let takenPaths = Set(taken.map(\.standardizedFileURL.path))
        func isFree(_ candidate: URL) -> Bool {
            let path = candidate.standardizedFileURL.path
            if path == current?.standardizedFileURL.path { return true }
            return !takenPaths.contains(path) && !FileManager.default.fileExists(atPath: path)
        }
        var candidate = url.appendingPathComponent("\(base).json")
        var n = 2
        while !isFree(candidate) {
            candidate = url.appendingPathComponent("\(base)-\(n).json")
            n += 1
        }
        return candidate
    }
}

/// A path relative to the config root, for messages.
func relativePath(_ url: URL) -> String {
    let root = ConfigPaths.root.standardizedFileURL.path
    let path = url.standardizedFileURL.path
    return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
}
