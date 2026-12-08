import Foundation

/// Something a key can do on this Mac: run a shell command or a Shortcut.
/// Stored as `~/.config/viabar/actions/<name>.json`.
///
/// A key triggers an action by sending the action's hotkey, which ViaBar
/// registers globally and programs into the keyboard for you.
struct Action: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var run: Run
    var hotkey: Hotkey?
    var whileRunning: Overlap = .runAgain
    var hud = HUDSettings()
    /// Key light: state → colour ("#RRGGBB") for the pad key wired to this action.
    /// A state with no colour turns the key dark.
    var colors: [String: String]?
    /// A command ViaBar runs on its own to learn the current state.
    var status: Status?

    struct Status: Codable, Equatable {
        var shell: String
        /// Seconds between checks (also run at launch and on wake). Default 60.
        var every: Double?

        var interval: Double { max(5, every ?? 60) }
    }

    enum Run: Equatable {
        case shell(command: String)
        case shortcut(name: String, input: String?)
    }

    /// What a new trigger does while the previous run hasn't finished.
    enum Overlap: String, Codable, CaseIterable, Identifiable {
        case runAgain = "run-again"
        case wait
        case ignore
        case restart

        var id: String { rawValue }
        var title: String {
            switch self {
            case .runAgain: return "Run again alongside it"
            case .wait: return "Wait, then run"
            case .ignore: return "Ignore the new press"
            case .restart: return "Stop it and start over"
            }
        }
    }

    struct HUDSettings: Codable, Equatable {
        var enabled = false
        /// Small heading above the text, e.g. "AC".
        var title = ""
        /// `output`: each line the command prints updates the HUD ("big|small").
        /// `fixed`: show `text` when triggered.
        var source: Source = .output
        var text = ""

        enum Source: String, Codable, CaseIterable, Identifiable {
            case output, fixed
            var id: String { rawValue }
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
            source = try c.decodeIfPresent(Source.self, forKey: .source) ?? .output
            text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        }
    }

    // MARK: Coding
    //
    // {
    //   "name": "Desk lamp",
    //   "run": { "shell": "~/bin/lamp.sh toggle" }      or { "shortcut": "Name", "input": "…" }
    //   "hotkey": "ctrl+alt+shift+F13",
    //   "whileRunning": "run-again",
    //   "hud": { "enabled": true, "title": "AC", "source": "output" },
    //   "colors": { "on": "#FFB000" },                     key light per state (others dark)
    //   "status": { "shell": "~/bin/lamp.sh status", "every": 60 }
    // }
    //
    // A line the command prints as "@state <name>" sets the state; it isn't shown on the HUD.

    enum CodingKeys: String, CodingKey { case id, name, run, hotkey, whileRunning, hud, colors, status }
    private enum RunKeys: String, CodingKey { case shell, shortcut, input }

    init(name: String, run: Run) {
        self.name = name
        self.run = run
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let r = try c.nestedContainer(keyedBy: RunKeys.self, forKey: .run)
        if let command = try r.decodeIfPresent(String.self, forKey: .shell) {
            run = .shell(command: command)
        } else if let shortcut = try r.decodeIfPresent(String.self, forKey: .shortcut) {
            run = .shortcut(name: shortcut, input: try r.decodeIfPresent(String.self, forKey: .input))
        } else {
            throw DecodingError.dataCorruptedError(forKey: .shell, in: r,
                                                   debugDescription: "“run” needs “shell” or “shortcut”")
        }
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        hotkey = try c.decodeIfPresent(Hotkey.self, forKey: .hotkey)
        whileRunning = try c.decodeIfPresent(Overlap.self, forKey: .whileRunning) ?? .runAgain
        hud = try c.decodeIfPresent(HUDSettings.self, forKey: .hud) ?? HUDSettings()
        colors = try c.decodeIfPresent([String: String].self, forKey: .colors)
        status = try c.decodeIfPresent(Status.self, forKey: .status)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        var r = c.nestedContainer(keyedBy: RunKeys.self, forKey: .run)
        switch run {
        case .shell(let command):
            try r.encode(command, forKey: .shell)
        case .shortcut(let name, let input):
            try r.encode(name, forKey: .shortcut)
            if let input, !input.isEmpty { try r.encode(input, forKey: .input) }
        }
        try c.encodeIfPresent(hotkey, forKey: .hotkey)
        try c.encode(whileRunning, forKey: .whileRunning)
        try c.encode(hud, forKey: .hud)
        if let colors, !colors.isEmpty { try c.encode(colors, forKey: .colors) }
        try c.encodeIfPresent(status, forKey: .status)
    }

    var summary: String {
        switch run {
        case .shell(let command): return command.isEmpty ? "No command" : command
        case .shortcut(let name, _): return name.isEmpty ? "No shortcut chosen" : "Shortcut: \(name)"
        }
    }
}

/// A key combination, written in files as e.g. "ctrl+alt+shift+F13".
struct Hotkey: Hashable, Codable, Sendable {
    var control = false
    var option = false
    var shift = false
    var command = false
    /// HID usage of the key (as sent by keyboards), e.g. 0x68 for F13.
    var usage: UInt8

    // MARK: Conversions

    /// HID modifier byte (0x01 Ctrl, 0x02 Shift, 0x04 Alt, 0x08 GUI), as used by pads.
    var hidModifiers: UInt8 {
        (control ? 0x01 : 0) | (shift ? 0x02 : 0) | (option ? 0x04 : 0) | (command ? 0x08 : 0)
    }

    /// QMK keycode: modifier bits in the high byte, key in the low byte (same in all VIA versions).
    var qmkKeycode: UInt16 { UInt16(hidModifiers) << 8 | UInt16(usage) }

    init(control: Bool = false, option: Bool = false, shift: Bool = false, command: Bool = false, usage: UInt8) {
        self.control = control
        self.option = option
        self.shift = shift
        self.command = command
        self.usage = usage
    }

    init?(hidModifiers mods: UInt8, usage: UInt8) {
        guard usage != 0 else { return nil }
        let m = mods | (mods >> 4)  // fold right-hand modifiers
        self.init(control: m & 0x01 != 0, option: m & 0x04 != 0, shift: m & 0x02 != 0,
                  command: m & 0x08 != 0, usage: usage)
    }

    /// From a QMK keycode in the modifier+key range (0x0000–0x1FFF).
    init?(qmkKeycode value: UInt16) {
        guard value <= 0x1FFF else { return nil }
        self.init(hidModifiers: UInt8((value >> 8) & 0x1F), usage: UInt8(value & 0xFF))
    }

    /// macOS virtual key code, for registering the hotkey.
    var macKeyCode: UInt16? { Self.keyCodeForUsage[usage] }

    private static let keyCodeForUsage: [UInt8: UInt16] = {
        var map: [UInt8: UInt16] = [:]
        for (code, usage) in HIDKeys.usageForKeyCode { map[usage] = code }
        return map
    }()

    var keyName: String {
        HIDKeys.all.first { $0.usage == usage }?.name ?? String(format: "0x%02X", usage)
    }

    /// "⌃⌥⇧F13"
    var display: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + keyName
    }

    /// "ctrl+alt+shift+F13"
    var text: String {
        var parts: [String] = []
        if control { parts.append("ctrl") }
        if option { parts.append("alt") }
        if shift { parts.append("shift") }
        if command { parts.append("cmd") }
        return (parts + [keyName]).joined(separator: "+")
    }

    init?(text: String) {
        var hotkey = Hotkey(usage: 0)
        var key: UInt8?
        for raw in text.split(separator: "+") {
            let part = raw.trimmingCharacters(in: .whitespaces)
            switch part.lowercased() {
            case "ctrl", "control", "⌃": hotkey.control = true
            case "alt", "opt", "option", "⌥": hotkey.option = true
            case "shift", "⇧": hotkey.shift = true
            case "cmd", "command", "gui", "⌘": hotkey.command = true
            default:
                key = HIDKeys.all.first { $0.name.caseInsensitiveCompare(part) == .orderedSame }?.usage
                if key == nil { return nil }
            }
        }
        guard let key else { return nil }
        hotkey.usage = key
        self = hotkey
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self)
        guard let hotkey = Hotkey(text: text) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "unknown hotkey “\(text)”")
        }
        self = hotkey
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(text)
    }

    /// Combinations ViaBar hands out to actions: F13–F20 with modifier sets
    /// nobody types by hand, so they don't clash with normal shortcuts.
    static let pool: [Hotkey] = {
        // F13, F16–F20. F14/F15 are skipped: macOS treats them as display
        // brightness keys, so they never reach a hotkey.
        let keys: [UInt8] = [0x68] + Array(0x6B...0x6F)
        let modifierSets: [(Bool, Bool, Bool, Bool)] = [  // ctrl, option, shift, command
            (true, true, true, false),
            (true, true, true, true),
            (true, true, false, true),
            (true, false, true, true),
            (false, true, true, true),
            (true, true, false, false),
        ]
        return modifierSets.flatMap { m in
            keys.map { Hotkey(control: m.0, option: m.1, shift: m.2, command: m.3, usage: $0) }
        }
    }()
}
