import Foundation
import SwiftUI

// Protocol for SDINNOVATION "SIDE-KEYBOARD" macro pads (v10x firmware).
// Documented by https://github.com/rickskelton/sd-macro-pad (docs/TECHNICAL_REFERENCE.md)
// and https://github.com/parsaj-dev/sdcx-keypad; reimplemented here.
//
// - Vendor interface: usage page 0xFF00, usage 2, 64-byte reports, no report id.
// - Request: [0x06, cmd, args…] zero-padded to 64 bytes.
// - Reply:   [0xAA, cmd, …]. A key-table read (0x08) is answered as 0x07.
// - Every write is a flash write: callers must not stream writes.

enum SDPadCommand {
    static let deviceInfo: UInt8 = 0x05
    static let readKeys: UInt8 = 0x08
    static let readKeysReply: UInt8 = 0x07
    static let writeKey: UInt8 = 0x10
    static let readLight: UInt8 = 0x0A
    static let writeLight: UInt8 = 0x0B
    static let readKeyColours: UInt8 = 0x13
    static let writeKeyColour: UInt8 = 0x14
    static let selectProfile: UInt8 = 0xFB
}

// MARK: - Models

/// Physical layout of a pad model. Keys occupy table slots 0…15; each knob owns
/// three slots from 16: press, clockwise, anticlockwise.
struct SDPadSpec: Equatable, Sendable {
    let name: String
    let columns: Int
    let rows: Int
    let knobs: Int
    /// Layout confirmed on real hardware (others come from the vendor's model list).
    let verified: Bool

    var keyCount: Int { columns * rows }
    static let firstKnobSlot = 16
    var entryCount: Int { Self.firstKnobSlot + 3 * knobs }

    func knobSlot(_ knob: Int, _ part: SDPadKnobPart) -> Int {
        Self.firstKnobSlot + knob * 3 + part.rawValue
    }

    var summary: String {
        "\(keyCount) keys · \(knobs) knob\(knobs == 1 ? "" : "s")"
    }
}

enum SDPadKnobPart: Int, CaseIterable, Sendable {
    case press = 0, clockwise = 1, anticlockwise = 2

    var label: String {
        switch self {
        case .press: return "Press"
        case .clockwise: return "Turn right"
        case .anticlockwise: return "Turn left"
        }
    }

    var symbol: String {
        switch self {
        case .press: return "smallcircle.filled.circle"
        case .clockwise: return "arrow.clockwise"
        case .anticlockwise: return "arrow.counterclockwise"
        }
    }
}

enum SDPadCatalog {
    /// Vendor IDs the pads enumerate with. Each model has its own vendor ID.
    static let vendorIDs: [Int] = Array(0x6D7B...0x6D83) + [0x0816]

    private static let models: [Int: SDPadSpec] = [
        key(0x6D7B, 0xDCFA): SDPadSpec(name: "SIDE-KEYBOARD 3-key", columns: 3, rows: 1, knobs: 1, verified: false),
        key(0x6D7C, 0xDCFB): SDPadSpec(name: "SIDE-KEYBOARD 4-key", columns: 4, rows: 1, knobs: 1, verified: false),
        key(0x6D80, 0xDC81): SDPadSpec(name: "SIDE-KEYBOARD 6-key", columns: 3, rows: 2, knobs: 1, verified: true),
        key(0x6D81, 0xDC82): SDPadSpec(name: "SIDE-KEYBOARD 8-key", columns: 4, rows: 2, knobs: 1, verified: false),
        key(0x6D7F, 0xDCFE): SDPadSpec(name: "SIDE-KEYBOARD 9-key", columns: 3, rows: 3, knobs: 1, verified: false),
        // Knob slots 16–21 confirmed populated on a real 10-key pad.
        key(0x6D82, 0xDC83): SDPadSpec(name: "SIDE-KEYBOARD 10-key", columns: 5, rows: 2, knobs: 2, verified: false),
        key(0x6D83, 0xDC84): SDPadSpec(name: "SIDE-KEYBOARD 12-key", columns: 4, rows: 3, knobs: 2, verified: false),
        key(0x6D7E, 0xDCFD): SDPadSpec(name: "SIDE-KEYBOARD 15-key", columns: 5, rows: 3, knobs: 3, verified: false),
        key(0x6D7D, 0xDCFC): SDPadSpec(name: "SIDE-KEYBOARD 16-key", columns: 4, rows: 4, knobs: 3, verified: true),
    ]

    private static func key(_ vid: Int, _ pid: Int) -> Int { vid << 16 | pid }

    /// The spec for a device, or nil if it isn't a known pad.
    static func spec(vendorID: Int, productID: Int) -> SDPadSpec? {
        if let spec = models[key(vendorID, productID)] { return spec }
        if vendorID == 0x0816, (0x246D...0x2475).contains(productID) {
            return SDPadSpec(name: "SIDE-KEYBOARD", columns: 4, rows: 4, knobs: 3, verified: false)
        }
        if (0x6D7B...0x6D83).contains(vendorID) {
            return SDPadSpec(name: "SIDE-KEYBOARD", columns: 4, rows: 4, knobs: 3, verified: false)
        }
        return nil
    }
}

// MARK: - Device info

struct SDPadInfo: Equatable, Sendable {
    var protocolVersion: Int
    var firmware: Int
    var profileCount: Int
    var activeProfile: Int
    var layerCount: Int

    init(reply r: [UInt8]) throws {
        guard r.count >= 18 else { throw SDPadError.badReply("device info too short") }
        let d = Array(r[5...])
        protocolVersion = Int(d[0]) | Int(d[1]) << 8
        firmware = Int(d[4]) | Int(d[5]) << 8
        profileCount = max(1, Int(d[10]))
        activeProfile = Int(d[11])
        layerCount = max(1, Int(d[12]))
    }
}

// MARK: - Key entries

/// One key-table entry: `[type, code1, code2, code3]`.
struct SDPadKeyEntry: Equatable, Hashable, Sendable {
    var bytes: [UInt8]

    init(bytes: [UInt8]) {
        self.bytes = Array((bytes + [0, 0, 0, 0]).prefix(4))
    }

    enum Kind: String, CaseIterable, Identifiable {
        case keystroke = "Keystroke"
        case media = "Media"
        case mouse = "Mouse"
        case disabled = "Disabled"
        var id: String { rawValue }
    }

    static let disabled = SDPadKeyEntry(bytes: [0x13, 0, 0, 0])

    static func keystroke(modifiers: UInt8, usage: UInt8) -> SDPadKeyEntry {
        SDPadKeyEntry(bytes: [0x20, modifiers, usage, 0])
    }

    static func media(_ usage: UInt16) -> SDPadKeyEntry {
        SDPadKeyEntry(bytes: [0x30, UInt8(usage & 0xFF), UInt8(usage >> 8), 0])
    }

    static func mouse(_ action: SDPadMouseAction) -> SDPadKeyEntry {
        SDPadKeyEntry(bytes: [0x10, action.buttons, 0, UInt8(bitPattern: action.wheel)])
    }

    var type: UInt8 { bytes[0] }

    /// The editable kind, or nil for entries this app shows but doesn't edit (macros etc).
    var kind: Kind? {
        switch type {
        case 0x20: return .keystroke
        case 0x30: return .media
        case 0x10: return SDPadMouseAction(entry: self) != nil ? .mouse : nil
        case 0x13: return .disabled
        default: return nil
        }
    }

    var modifiers: UInt8 { type == 0x20 ? bytes[1] : 0 }
    var usage: UInt8 { type == 0x20 ? bytes[2] : 0 }
    var mediaUsage: UInt16 { type == 0x30 ? UInt16(bytes[1]) | UInt16(bytes[2]) << 8 : 0 }

    /// Short label for a keycap.
    var label: String {
        switch type {
        case 0x20:
            let mods = SDPadModifiers.symbols(bytes[1])
            let key = bytes[2] == 0 ? "" : HIDKeys.name(for: bytes[2])
            let text = mods + key
            return text.isEmpty ? "—" : text
        case 0x30:
            return SDPadMedia.name(for: mediaUsage)
        case 0x10:
            return SDPadMouseAction(entry: self)?.name ?? "Mouse"
        case 0x13:
            return "—"
        case 0x60:
            return "Macro \(Int(bytes[1]) + 1)"
        case 0x40:
            return "System"
        case 0x1F:
            return "Pad fn \(bytes[1])"
        default:
            return String(format: "0x%02X", type)
        }
    }
}

enum SDPadModifiers {
    static let control: UInt8 = 0x01
    static let shift: UInt8 = 0x02
    static let option: UInt8 = 0x04
    static let command: UInt8 = 0x08

    /// macOS-style modifier symbols; right-hand modifiers are folded into the left.
    static func symbols(_ mask: UInt8) -> String {
        let m = mask | (mask >> 4)
        var s = ""
        if m & control != 0 { s += "⌃" }
        if m & option != 0 { s += "⌥" }
        if m & shift != 0 { s += "⇧" }
        if m & command != 0 { s += "⌘" }
        return s
    }
}

enum SDPadMouseAction: String, CaseIterable, Identifiable, Sendable {
    case leftClick = "Left click"
    case rightClick = "Right click"
    case middleClick = "Middle click"
    case back = "Back button"
    case forward = "Forward button"
    case scrollUp = "Scroll up"
    case scrollDown = "Scroll down"

    var id: String { rawValue }
    var name: String { rawValue }

    var buttons: UInt8 {
        switch self {
        case .leftClick: return 1
        case .rightClick: return 2
        case .middleClick: return 4
        case .back: return 8
        case .forward: return 16
        case .scrollUp, .scrollDown: return 0
        }
    }

    var wheel: Int8 {
        switch self {
        case .scrollUp: return 1
        case .scrollDown: return -1
        default: return 0
        }
    }

    init?(entry: SDPadKeyEntry) {
        guard entry.type == 0x10 else { return nil }
        let wheel = Int8(bitPattern: entry.bytes[3])
        if let match = Self.allCases.first(where: { $0.buttons == entry.bytes[1] && $0.wheel == wheel }) {
            self = match
        } else {
            return nil
        }
    }
}

enum SDPadMedia {
    static let all: [(usage: UInt16, name: String)] = [
        (0xE2, "Mute"), (0xE9, "Volume Up"), (0xEA, "Volume Down"),
        (0xCD, "Play/Pause"), (0xB5, "Next Track"), (0xB6, "Previous Track"), (0xB7, "Stop"),
        (0x6F, "Brightness Up"), (0x70, "Brightness Down"),
        (0x192, "Calculator"), (0x18A, "Mail"), (0x221, "Search"), (0x223, "Browser Home"),
        (0x224, "Browser Back"), (0x225, "Browser Forward"), (0x227, "Browser Refresh"),
    ]

    static func name(for usage: UInt16) -> String {
        all.first { $0.usage == usage }?.name ?? String(format: "Media 0x%03X", usage)
    }
}

// MARK: - Lighting

struct SDPadLight: Equatable, Sendable, Codable {
    var type: UInt8 = 1
    var mode: UInt8 = 4
    var brightness: UInt8 = 4
    var speed: UInt8 = 2
    var direction: UInt8 = 0
    var customColour: Bool = false
    var hue: UInt8 = 0
    var saturation: UInt8 = 255
    var value: UInt8 = 255

    enum Mode: UInt8, CaseIterable, Identifiable {
        case off = 0, solid = 1, breathing = 2, reactive = 3, tide = 4, perKey = 5
        var id: UInt8 { rawValue }
        var name: String {
            switch self {
            case .off: return "Off"
            case .solid: return "Solid"
            case .breathing: return "Breathing"
            case .reactive: return "Light on key press"
            case .tide: return "Tide"
            case .perKey: return "Per-key colours"
            }
        }
        /// Whether the colour setting applies (tide always cycles; per-key has its own colours).
        var usesColour: Bool { self == .solid || self == .breathing || self == .reactive }
        var usesSpeed: Bool { self == .breathing || self == .reactive || self == .tide }
    }

    init() {}

    init(reply r: [UInt8]) throws {
        guard r.count >= 16 else { throw SDPadError.badReply("lighting reply too short") }
        type = r[5]; mode = r[7]; brightness = r[8]; speed = r[9]; direction = r[10]
        customColour = r[11] != 0
        hue = r[13]; saturation = r[14]; value = r[15]
    }

    var requestPayload: [UInt8] {
        let flag: UInt8 = customColour && mode != 0 ? 1 : 0
        return [SDPadCommand.writeLight, 0x0B, 0x00, 0x00, type, 0x00, mode, brightness,
                min(speed, 4), direction, flag, 0x00, hue, saturation, value]
    }

    var color: Color {
        Color(hue: Double(hue) / 255, saturation: Double(saturation) / 255, brightness: Double(value) / 255)
    }

    mutating func setColor(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .red
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        hue = UInt8(clamping: Int((h * 255).rounded()))
        saturation = UInt8(clamping: Int((s * 255).rounded()))
        value = UInt8(clamping: Int((b * 255).rounded()))
    }
}

struct SDPadRGB: Equatable, Sendable {
    var r: UInt8, g: UInt8, b: UInt8

    var color: Color { Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255) }

    init(r: UInt8, g: UInt8, b: UInt8) { self.r = r; self.g = g; self.b = b }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .green
        r = UInt8(clamping: Int((ns.redComponent * 255).rounded()))
        g = UInt8(clamping: Int((ns.greenComponent * 255).rounded()))
        b = UInt8(clamping: Int((ns.blueComponent * 255).rounded()))
    }
}

// MARK: - Errors

enum SDPadError: LocalizedError {
    case disconnected
    case timeout(command: UInt8)
    case writeFailed(IOReturn)
    case badReply(String)

    var errorDescription: String? {
        switch self {
        case .disconnected: return "The pad was disconnected."
        case .timeout(let cmd): return String(format: "The pad did not answer command 0x%02X.", cmd)
        case .writeFailed(let kr): return String(format: "Sending to the pad failed (0x%08X).", kr)
        case .badReply(let why): return "Unexpected reply from the pad: \(why)."
        }
    }
}

// MARK: - HID keyboard usages

enum HIDKeys {
    /// Keys offered in the picker, in display order.
    static let all: [(usage: UInt8, name: String)] = {
        var list: [(UInt8, String)] = []
        for (i, c) in "ABCDEFGHIJKLMNOPQRSTUVWXYZ".enumerated() { list.append((UInt8(0x04 + i), String(c))) }
        for (i, c) in "1234567890".enumerated() { list.append((UInt8(0x1E + i), String(c))) }
        list += [(0x28, "Return"), (0x29, "Esc"), (0x2A, "Delete"), (0x2B, "Tab"), (0x2C, "Space"),
                 (0x2D, "-"), (0x2E, "="), (0x2F, "["), (0x30, "]"), (0x31, "\\"), (0x33, ";"),
                 (0x34, "'"), (0x35, "`"), (0x36, ","), (0x37, "."), (0x38, "/"), (0x39, "Caps Lock")]
        for i in 0..<12 { list.append((UInt8(0x3A + i), "F\(i + 1)")) }
        for i in 0..<12 { list.append((UInt8(0x68 + i), "F\(i + 13)")) }
        list += [(0x46, "Print Screen"), (0x47, "Scroll Lock"), (0x48, "Pause"), (0x49, "Insert"),
                 (0x4A, "Home"), (0x4B, "Page Up"), (0x4C, "Fwd Delete"), (0x4D, "End"),
                 (0x4E, "Page Down"), (0x4F, "→"), (0x50, "←"), (0x51, "↓"), (0x52, "↑"),
                 (0x53, "Num Lock"), (0x54, "Num /"), (0x55, "Num *"), (0x56, "Num -"),
                 (0x57, "Num +"), (0x58, "Num Enter")]
        for (i, c) in "1234567890".enumerated() { list.append((UInt8(0x59 + i), "Num \(c)")) }
        list += [(0x63, "Num ."), (0x67, "Num ="), (0x64, "§"), (0x65, "Menu")]
        return list
    }()

    private static let byUsage: [UInt8: String] = Dictionary(all.map { ($0.usage, $0.name) },
                                                             uniquingKeysWith: { a, _ in a })

    static func name(for usage: UInt8) -> String {
        byUsage[usage] ?? String(format: "0x%02X", usage)
    }

    /// macOS virtual key code (kVK_*) → HID keyboard usage, for recording shortcuts.
    static let usageForKeyCode: [UInt16: UInt8] = [
        0x00: 0x04, 0x0B: 0x05, 0x08: 0x06, 0x02: 0x07, 0x0E: 0x08, 0x03: 0x09, 0x05: 0x0A,
        0x04: 0x0B, 0x22: 0x0C, 0x26: 0x0D, 0x28: 0x0E, 0x25: 0x0F, 0x2E: 0x10, 0x2D: 0x11,
        0x1F: 0x12, 0x23: 0x13, 0x0C: 0x14, 0x0F: 0x15, 0x01: 0x16, 0x11: 0x17, 0x20: 0x18,
        0x09: 0x19, 0x0D: 0x1A, 0x07: 0x1B, 0x10: 0x1C, 0x06: 0x1D,
        0x12: 0x1E, 0x13: 0x1F, 0x14: 0x20, 0x15: 0x21, 0x17: 0x22, 0x16: 0x23, 0x1A: 0x24,
        0x1C: 0x25, 0x19: 0x26, 0x1D: 0x27,
        0x24: 0x28, 0x35: 0x29, 0x33: 0x2A, 0x30: 0x2B, 0x31: 0x2C, 0x1B: 0x2D, 0x18: 0x2E,
        0x21: 0x2F, 0x1E: 0x30, 0x2A: 0x31, 0x29: 0x33, 0x27: 0x34, 0x32: 0x35, 0x2B: 0x36,
        0x2F: 0x37, 0x2C: 0x38, 0x39: 0x39, 0x0A: 0x64,
        0x7A: 0x3A, 0x78: 0x3B, 0x63: 0x3C, 0x76: 0x3D, 0x60: 0x3E, 0x61: 0x3F, 0x62: 0x40,
        0x64: 0x41, 0x65: 0x42, 0x6D: 0x43, 0x67: 0x44, 0x6F: 0x45,
        0x69: 0x68, 0x6B: 0x69, 0x71: 0x6A, 0x6A: 0x6B, 0x40: 0x6C, 0x4F: 0x6D, 0x50: 0x6E, 0x5A: 0x6F,
        0x72: 0x49, 0x73: 0x4A, 0x74: 0x4B, 0x75: 0x4C, 0x77: 0x4D, 0x79: 0x4E,
        0x7C: 0x4F, 0x7B: 0x50, 0x7D: 0x51, 0x7E: 0x52,
        0x47: 0x53, 0x4B: 0x54, 0x43: 0x55, 0x4E: 0x56, 0x45: 0x57, 0x4C: 0x58,
        0x53: 0x59, 0x54: 0x5A, 0x55: 0x5B, 0x56: 0x5C, 0x57: 0x5D, 0x58: 0x5E, 0x59: 0x5F,
        0x5B: 0x60, 0x5C: 0x61, 0x52: 0x62, 0x41: 0x63, 0x51: 0x67,
    ]
}
