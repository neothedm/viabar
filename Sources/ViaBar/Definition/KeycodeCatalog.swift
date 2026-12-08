import Foundation

/// QMK keycode values. Firmware speaking VIA protocol 12 or later uses the
/// QMK 0.19+ numbering (`v12`); older firmware uses the original VIA table
/// (`legacy`). Basic keys and media keys are the same in both; layer keys,
/// mod-taps, mouse keys, lighting and custom keycodes moved.
enum KeycodeCatalog {

    /// A layer key: hold, toggle or switch to a layer.
    enum LayerOp: String, CaseIterable {
        case momentary = "MO"   // active while held: a Fn key
        case toggle = "TG"
        case to = "TO"
        case defaultLayer = "DF"
        case oneShot = "OSL"
        case tapToggle = "TT"

        var title: String {
            switch self {
            case .momentary: return "Hold for layer (MO)"
            case .toggle: return "Toggle layer (TG)"
            case .to: return "Switch to layer (TO)"
            case .defaultLayer: return "Set default layer (DF)"
            case .oneShot: return "One-shot layer (OSL)"
            case .tapToggle: return "Tap-toggle layer (TT)"
            }
        }
    }

    struct Table {
        let nameToByte: [String: UInt16]
        let byteToName: [UInt16: String]
        let layerOpBase: [LayerOp: UInt16]
        let layerOpMask: UInt16
        let modTapRange: ClosedRange<UInt16>
        let macroRange: ClosedRange<UInt16>
        var customKeycodeBase: UInt16

        init(names: [String: UInt16], layerOpBase: [LayerOp: UInt16], layerOpMask: UInt16,
             modTapRange: ClosedRange<UInt16>, macroRange: ClosedRange<UInt16>, customKeycodeBase: UInt16) {
            nameToByte = names
            var map: [UInt16: String] = [:]
            for (name, byte) in names {
                // Prefer the shortest name, then alphabetical, for a stable result.
                if let existing = map[byte], (existing.count, existing) <= (name.count, name) { continue }
                map[byte] = name
            }
            byteToName = map
            self.layerOpBase = layerOpBase
            self.layerOpMask = layerOpMask
            self.modTapRange = modTapRange
            self.macroRange = macroRange
            self.customKeycodeBase = customKeycodeBase
        }

        func encode(_ op: LayerOp, layer: Int) -> UInt16 {
            (layerOpBase[op] ?? 0) | (UInt16(layer) & layerOpMask)
        }

        func decodeLayerOp(_ value: UInt16) -> (op: LayerOp, layer: Int)? {
            for (op, base) in layerOpBase where value & ~layerOpMask == base {
                return (op, Int(value & layerOpMask))
            }
            return nil
        }

        /// Layer-tap (`LT(layer, key)`): the same range in both tables.
        func decodeLayerTap(_ value: UInt16) -> (layer: Int, key: UInt16)? {
            guard (0x4000...0x4FFF).contains(value) else { return nil }
            return (Int((value >> 8) & 0x0F), value & 0xFF)
        }

        /// Mod-tap (`MT(mods, key)`): modifier bits are 0x01 Ctrl, 0x02 Shift,
        /// 0x04 Alt, 0x08 GUI, 0x10 right-hand.
        func decodeModTap(_ value: UInt16) -> (mods: UInt16, key: UInt16)? {
            guard modTapRange.contains(value) else { return nil }
            return ((value >> 8) & 0x1F, value & 0xFF)
        }
    }

    static let legacy = Table(
        names: basicNames.merging(legacyExtraNames) { a, _ in a },
        layerOpBase: [.to: 0x5000, .momentary: 0x5100, .defaultLayer: 0x5200,
                      .toggle: 0x5300, .oneShot: 0x5400, .tapToggle: 0x5800],
        layerOpMask: 0x00FF,
        modTapRange: 0x6000...0x7FFF,
        macroRange: 0x5F12...0x5F21,
        customKeycodeBase: 0x5F80)

    static let v12 = Table(
        names: basicNames.merging(v12ExtraNames) { a, _ in a },
        layerOpBase: [.to: 0x5200, .momentary: 0x5220, .defaultLayer: 0x5240,
                      .toggle: 0x5260, .oneShot: 0x5280, .tapToggle: 0x52C0],
        layerOpMask: 0x001F,
        modTapRange: 0x2000...0x3FFF,
        macroRange: 0x7700...0x777F,
        customKeycodeBase: 0x7E00)

    static func table(forProtocol version: Int) -> Table {
        version >= 12 ? v12 : legacy
    }

    /// Base for firmware custom keycodes on old firmware ("via custom" range).
    static let defaultCustomKeycodeBase: UInt16 = 0x5F80

    // MARK: - Names

    /// Keys numbered identically in both tables (HID usages and consumer keys).
    private static let basicNames: [String: UInt16] = [
        "KC_NO": 0x0000, "KC_TRNS": 0x0001,
        "KC_A": 0x0004, "KC_B": 0x0005, "KC_C": 0x0006, "KC_D": 0x0007, "KC_E": 0x0008,
        "KC_F": 0x0009, "KC_G": 0x000A, "KC_H": 0x000B, "KC_I": 0x000C, "KC_J": 0x000D,
        "KC_K": 0x000E, "KC_L": 0x000F, "KC_M": 0x0010, "KC_N": 0x0011, "KC_O": 0x0012,
        "KC_P": 0x0013, "KC_Q": 0x0014, "KC_R": 0x0015, "KC_S": 0x0016, "KC_T": 0x0017,
        "KC_U": 0x0018, "KC_V": 0x0019, "KC_W": 0x001A, "KC_X": 0x001B, "KC_Y": 0x001C,
        "KC_Z": 0x001D,
        "KC_1": 0x001E, "KC_2": 0x001F, "KC_3": 0x0020, "KC_4": 0x0021, "KC_5": 0x0022,
        "KC_6": 0x0023, "KC_7": 0x0024, "KC_8": 0x0025, "KC_9": 0x0026, "KC_0": 0x0027,
        "KC_ENT": 0x0028, "KC_ESC": 0x0029, "KC_BSPC": 0x002A, "KC_TAB": 0x002B,
        "KC_SPC": 0x002C, "KC_MINS": 0x002D, "KC_EQL": 0x002E, "KC_LBRC": 0x002F,
        "KC_RBRC": 0x0030, "KC_BSLS": 0x0031, "KC_NUHS": 0x0032, "KC_SCLN": 0x0033,
        "KC_QUOT": 0x0034, "KC_GRV": 0x0035, "KC_COMM": 0x0036, "KC_DOT": 0x0037,
        "KC_SLSH": 0x0038, "KC_CAPS": 0x0039,
        "KC_F1": 0x003A, "KC_F2": 0x003B, "KC_F3": 0x003C, "KC_F4": 0x003D, "KC_F5": 0x003E,
        "KC_F6": 0x003F, "KC_F7": 0x0040, "KC_F8": 0x0041, "KC_F9": 0x0042, "KC_F10": 0x0043,
        "KC_F11": 0x0044, "KC_F12": 0x0045, "KC_F13": 0x0068, "KC_F14": 0x0069, "KC_F15": 0x006A,
        "KC_F16": 0x006B, "KC_F17": 0x006C, "KC_F18": 0x006D, "KC_F19": 0x006E, "KC_F20": 0x006F,
        "KC_F21": 0x0070, "KC_F22": 0x0071, "KC_F23": 0x0072, "KC_F24": 0x0073,
        "KC_PSCR": 0x0046, "KC_SLCK": 0x0047, "KC_PAUS": 0x0048, "KC_INS": 0x0049,
        "KC_HOME": 0x004A, "KC_PGUP": 0x004B, "KC_DEL": 0x004C, "KC_END": 0x004D,
        "KC_PGDN": 0x004E, "KC_RGHT": 0x004F, "KC_LEFT": 0x0050, "KC_DOWN": 0x0051,
        "KC_UP": 0x0052, "KC_NLCK": 0x0053,
        "KC_PSLS": 0x0054, "KC_PAST": 0x0055, "KC_PMNS": 0x0056, "KC_PPLS": 0x0057,
        "KC_PENT": 0x0058, "KC_P1": 0x0059, "KC_P2": 0x005A, "KC_P3": 0x005B, "KC_P4": 0x005C,
        "KC_P5": 0x005D, "KC_P6": 0x005E, "KC_P7": 0x005F, "KC_P8": 0x0060, "KC_P9": 0x0061,
        "KC_P0": 0x0062, "KC_PDOT": 0x0063, "KC_NUBS": 0x0064, "KC_APP": 0x0065,
        "KC_POWER": 0x0066, "KC_PEQL": 0x0067,
        "KC_EXECUTE": 0x0074, "KC_HELP": 0x0075, "KC_MENU": 0x0076, "KC_SELECT": 0x0077,
        "KC_STOP": 0x0078, "KC_AGAIN": 0x0079, "KC_UNDO": 0x007A, "KC_CUT": 0x007B,
        "KC_COPY": 0x007C, "KC_PASTE": 0x007D, "KC_FIND": 0x007E,
        "KC_INT1": 0x0087, "KC_KANA": 0x0088, "KC_JYEN": 0x0089, "KC_HENK": 0x008A,
        "KC_MHEN": 0x008B,
        "KC_MUTE": 0x00A8, "KC_VOLU": 0x00A9, "KC_VOLD": 0x00AA, "KC_MNXT": 0x00AB,
        "KC_MPRV": 0x00AC, "KC_MSTP": 0x00AD, "KC_MPLY": 0x00AE, "KC_MAIL": 0x00B1,
        "KC_CALC": 0x00B2, "KC_MYCM": 0x00B3, "KC_WWW_SEARCH": 0x00B4, "KC_WWW_HOME": 0x00B5,
        "KC_WWW_BACK": 0x00B6, "KC_WWW_FORWARD": 0x00B7, "KC_WWW_STOP": 0x00B8,
        "KC_WWW_REFRESH": 0x00B9, "KC_WWW_FAVORITES": 0x00BA,
        "KC_MFFD": 0x00BB, "KC_MRWD": 0x00BC, "KC_BRIU": 0x00BD, "KC_BRID": 0x00BE,
        "KC_LCTL": 0x00E0, "KC_LSFT": 0x00E1, "KC_LALT": 0x00E2, "KC_LGUI": 0x00E3,
        "KC_RCTL": 0x00E4, "KC_RSFT": 0x00E5, "KC_RALT": 0x00E6, "KC_RGUI": 0x00E7,
    ]

    /// Original VIA table (`key-to-byte/default.ts`).
    private static let legacyExtraNames: [String: UInt16] = [
        "KC_MS_UP": 0x00F0, "KC_MS_DOWN": 0x00F1, "KC_MS_LEFT": 0x00F2, "KC_MS_RIGHT": 0x00F3,
        "KC_MS_BTN1": 0x00F4, "KC_MS_BTN2": 0x00F5, "KC_MS_BTN3": 0x00F6,
        "KC_MS_BTN4": 0x00F7, "KC_MS_BTN5": 0x00F8,
        "KC_MS_WH_UP": 0x00F9, "KC_MS_WH_DOWN": 0x00FA, "KC_MS_WH_LEFT": 0x00FB,
        "KC_MS_WH_RIGHT": 0x00FC,
        "RESET": 0x5C00, "DEBUG": 0x5C01, "MAGIC_TOGGLE_NKRO": 0x5C14, "KC_GESC": 0x5C16,
        "AU_ON": 0x5C1D, "AU_OFF": 0x5C1E, "AU_TOG": 0x5C1F,
        "CLICKY_TOGGLE": 0x5C20, "CLICKY_ENABLE": 0x5C21, "CLICKY_DISABLE": 0x5C22,
        "CLICKY_UP": 0x5C23, "CLICKY_DOWN": 0x5C24, "CLICKY_RESET": 0x5C25,
        "MU_ON": 0x5C26, "MU_OFF": 0x5C27, "MU_TOG": 0x5C28, "MU_MOD": 0x5C29,
        "BL_ON": 0x5CBB, "BL_OFF": 0x5CBC, "BL_DEC": 0x5CBD, "BL_INC": 0x5CBE,
        "BL_TOGG": 0x5CBF, "BL_STEP": 0x5CC0, "BL_BRTG": 0x5CC1,
        "RGB_TOG": 0x5CC2, "RGB_MOD": 0x5CC3, "RGB_RMOD": 0x5CC4, "RGB_HUI": 0x5CC5,
        "RGB_HUD": 0x5CC6, "RGB_SAI": 0x5CC7, "RGB_SAD": 0x5CC8, "RGB_VAI": 0x5CC9,
        "RGB_VAD": 0x5CCA, "RGB_SPI": 0x5CCB, "RGB_SPD": 0x5CCC,
        "RGB_M_P": 0x5CCD, "RGB_M_B": 0x5CCE, "RGB_M_R": 0x5CCF, "RGB_M_SW": 0x5CD0,
        "RGB_M_SN": 0x5CD1, "RGB_M_K": 0x5CD2, "RGB_M_X": 0x5CD3, "RGB_M_G": 0x5CD4,
        "KC_LSPO": 0x5CD7, "KC_RSPC": 0x5CD8, "KC_SFTENT": 0x5CD9,
        "KC_LCPO": 0x5CF3, "KC_RCPC": 0x5CF4, "KC_LAPO": 0x5CF5, "KC_RAPC": 0x5CF6,
        "BR_INC": 0x5F00, "BR_DEC": 0x5F01, "EF_INC": 0x5F02, "EF_DEC": 0x5F03,
        "ES_INC": 0x5F04, "ES_DEC": 0x5F05, "H1_INC": 0x5F06, "H1_DEC": 0x5F07,
        "S1_INC": 0x5F08, "S1_DEC": 0x5F09, "H2_INC": 0x5F0A, "H2_DEC": 0x5F0B,
        "S2_INC": 0x5F0C, "S2_DEC": 0x5F0D,
        "FN_MO13": 0x5F10, "FN_MO23": 0x5F11,
    ]

    /// QMK 0.19+ numbering, used by VIA protocol 12 (`key-to-byte/v12.ts`).
    private static let v12ExtraNames: [String: UInt16] = [
        "KC_MCTL": 0x00C1, "KC_LPAD": 0x00C2,
        "KC_MS_UP": 0x00CD, "KC_MS_DOWN": 0x00CE, "KC_MS_LEFT": 0x00CF, "KC_MS_RIGHT": 0x00D0,
        "KC_MS_BTN1": 0x00D1, "KC_MS_BTN2": 0x00D2, "KC_MS_BTN3": 0x00D3,
        "KC_MS_BTN4": 0x00D4, "KC_MS_BTN5": 0x00D5,
        "KC_MS_WH_UP": 0x00D9, "KC_MS_WH_DOWN": 0x00DA, "KC_MS_WH_LEFT": 0x00DB,
        "KC_MS_WH_RIGHT": 0x00DC,
        "GU_TOGG": 0x700B, "NK_TOGG": 0x7013,
        "BL_ON": 0x7800, "BL_OFF": 0x7801, "BL_TOGG": 0x7802, "BL_DEC": 0x7803,
        "BL_INC": 0x7804, "BL_STEP": 0x7805, "BL_BRTG": 0x7806,
        "RGB_TOG": 0x7820, "RGB_MOD": 0x7821, "RGB_RMOD": 0x7822, "RGB_HUI": 0x7823,
        "RGB_HUD": 0x7824, "RGB_SAI": 0x7825, "RGB_SAD": 0x7826, "RGB_VAI": 0x7827,
        "RGB_VAD": 0x7828, "RGB_SPI": 0x7829, "RGB_SPD": 0x782A,
        "RGB_M_P": 0x782B, "RGB_M_B": 0x782C, "RGB_M_R": 0x782D, "RGB_M_SW": 0x782E,
        "RGB_M_SN": 0x782F, "RGB_M_K": 0x7830, "RGB_M_X": 0x7831, "RGB_M_G": 0x7832,
        "QK_BOOT": 0x7C00, "QK_RBT": 0x7C01, "DB_TOGG": 0x7C02, "EE_CLR": 0x7C03,
        "KC_GESC": 0x7C16,
    ]

    // MARK: - Decoding

    /// QMK-style identifier for a keycode value (e.g. `KC_A`, `MO(1)`, `MT(LCTL, KC_A)`).
    static func label(for value: UInt16, table: Table,
                      customKeycodes: [KeyboardDefinition.CustomKeycode]) -> String {
        if let custom = customKeycode(value, table: table, customKeycodes: customKeycodes) {
            return custom
        }
        if let name = table.byteToName[value] { return name }

        // Modifier combos: 0x0100-0x1FFF -> LCTL(key) etc.
        if (0x0100...0x1FFF).contains(value) {
            let mods = modNames(value >> 8)
            let keyName = table.byteToName[value & 0xFF] ?? String(format: "0x%02X", value & 0xFF)
            return mods.isEmpty ? keyName : "\(mods.joined(separator: "+"))(\(keyName))"
        }
        if let (mods, key) = table.decodeModTap(value) {
            let keyName = table.byteToName[key] ?? String(format: "0x%02X", key)
            return "MT(\(modNames(mods).joined(separator: "|")), \(keyName))"
        }
        if let (layer, key) = table.decodeLayerTap(value) {
            let keyName = table.byteToName[key] ?? String(format: "0x%02X", key)
            return "LT(\(layer), \(keyName))"
        }
        if let (op, layer) = table.decodeLayerOp(value) {
            return "\(op.rawValue)(\(layer))"
        }
        if table.macroRange.contains(value) {
            return "M\(value - table.macroRange.lowerBound)"
        }
        if value >= table.customKeycodeBase, value < table.customKeycodeBase + 0x40 {
            return "USER\(value - table.customKeycodeBase)"
        }
        return String(format: "0x%04X", value)
    }

    static func customKeycode(_ value: UInt16, table: Table,
                              customKeycodes: [KeyboardDefinition.CustomKeycode]) -> String? {
        let base = table.customKeycodeBase
        guard value >= base, Int(value - base) < customKeycodes.count else { return nil }
        return customKeycodes[Int(value - base)].display
    }

    /// Modifier bits 0x01 Ctrl, 0x02 Shift, 0x04 Alt, 0x08 GUI, 0x10 right-hand.
    private static func modNames(_ bits: UInt16) -> [String] {
        let side = bits & 0x10 != 0 ? "R" : "L"
        return [(0x01, "CTL"), (0x02, "SFT"), (0x04, "ALT"), (0x08, "GUI")]
            .filter { bits & $0.0 != 0 }
            .map { side + $0.1 }
    }

    // MARK: - Picker categories

    enum Category: String, CaseIterable, Identifiable {
        case actions = "Actions"
        case letters = "Letters"
        case numbers = "Numbers & Symbols"
        case editing = "Editing & Navigation"
        case function = "F-Keys"
        case media = "Media & System"
        case layers = "Layers & Fn"
        case modifiers = "Modifiers"
        case mouse = "Mouse"
        case numpad = "Numpad"
        case lighting = "Lighting"
        case special = "Special"

        var id: String { rawValue }
    }

    static func category(forName name: String, value: UInt16) -> Category {
        if name.hasPrefix("RGB_") || name.hasPrefix("BL_") { return .lighting }
        if name.hasPrefix("KC_MS_") { return .mouse }
        switch value {
        case 0x04...0x1D: return .letters
        case 0x1E...0x27, 0x2D...0x38, 0x64: return .numbers
        case 0x28...0x2C, 0x39, 0x46...0x53, 0x65: return .editing
        case 0x3A...0x45, 0x68...0x73: return .function
        case 0x54...0x63, 0x67: return .numpad
        case 0xA8...0xC2: return .media
        case 0xE0...0xE7: return .modifiers
        default: return .special
        }
    }
}
