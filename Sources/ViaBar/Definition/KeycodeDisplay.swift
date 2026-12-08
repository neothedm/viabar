import Foundation

/// Keycap-style labels for QMK keycodes: what is printed on the key rather
/// than the QMK identifier (`A` instead of `KC_A`, `;` instead of `KC_SCLN`).
extension KeycodeCatalog {
    private static let friendlyNames: [String: String] = [
        "KC_NO": "", "KC_TRNS": "▽",
        "KC_ENT": "Enter", "KC_ESC": "Esc", "KC_BSPC": "⌫", "KC_TAB": "Tab", "KC_SPC": "Space",
        "KC_MINS": "-", "KC_EQL": "=", "KC_LBRC": "[", "KC_RBRC": "]", "KC_BSLS": "\\",
        "KC_NUHS": "#", "KC_SCLN": ";", "KC_QUOT": "'", "KC_GRV": "`", "KC_COMM": ",",
        "KC_DOT": ".", "KC_SLSH": "/", "KC_CAPS": "Caps", "KC_NUBS": "\\",
        "KC_PSCR": "PrtSc", "KC_SLCK": "ScrLk", "KC_PAUS": "Pause", "KC_INS": "Ins",
        "KC_HOME": "Home", "KC_PGUP": "PgUp", "KC_DEL": "Del", "KC_END": "End", "KC_PGDN": "PgDn",
        "KC_RGHT": "→", "KC_LEFT": "←", "KC_DOWN": "↓", "KC_UP": "↑",
        "KC_NLCK": "NumLk", "KC_PSLS": "Num /", "KC_PAST": "Num *", "KC_PMNS": "Num -",
        "KC_PPLS": "Num +", "KC_PENT": "Num ⏎", "KC_PDOT": "Num .", "KC_PEQL": "Num =",
        "KC_APP": "Menu", "KC_POWER": "Power", "KC_EXECUTE": "Exec", "KC_HELP": "Help",
        "KC_MENU": "Menu", "KC_SELECT": "Select", "KC_STOP": "Stop", "KC_AGAIN": "Again",
        "KC_UNDO": "Undo", "KC_CUT": "Cut", "KC_COPY": "Copy", "KC_PASTE": "Paste", "KC_FIND": "Find",
        "KC_INT1": "Ro", "KC_KANA": "Kana", "KC_JYEN": "¥", "KC_HENK": "Henk", "KC_MHEN": "MHen",
        "KC_LCTL": "Ctrl", "KC_LSFT": "Shift", "KC_LALT": "⌥ Opt", "KC_LGUI": "⌘ Cmd",
        "KC_RCTL": "R Ctrl", "KC_RSFT": "R Shift", "KC_RALT": "R ⌥", "KC_RGUI": "R ⌘",
        "KC_MUTE": "Mute", "KC_VOLU": "Vol +", "KC_VOLD": "Vol −", "KC_MNXT": "Next",
        "KC_MPRV": "Prev", "KC_MSTP": "Stop", "KC_MPLY": "Play/Pause", "KC_MAIL": "Mail",
        "KC_MFFD": "Fast Fwd", "KC_MRWD": "Rewind", "KC_MCTL": "Mission Ctrl", "KC_LPAD": "Launchpad",
        "KC_CALC": "Calc", "KC_MYCM": "My PC", "KC_WWW_SEARCH": "Search", "KC_WWW_HOME": "Web Home",
        "KC_WWW_BACK": "Back", "KC_WWW_FORWARD": "Fwd", "KC_WWW_STOP": "Web Stop",
        "KC_WWW_REFRESH": "Refresh", "KC_WWW_FAVORITES": "Favs", "KC_BRIU": "Bri +", "KC_BRID": "Bri −",
        "KC_MS_UP": "Mouse ↑", "KC_MS_DOWN": "Mouse ↓", "KC_MS_LEFT": "Mouse ←", "KC_MS_RIGHT": "Mouse →",
        "KC_MS_BTN1": "Click 1", "KC_MS_BTN2": "Click 2", "KC_MS_BTN3": "Click 3",
        "KC_MS_BTN4": "Click 4", "KC_MS_BTN5": "Click 5",
        "KC_MS_WH_UP": "Wheel ↑", "KC_MS_WH_DOWN": "Wheel ↓", "KC_MS_WH_LEFT": "Wheel ←",
        "KC_MS_WH_RIGHT": "Wheel →",
        "RESET": "Bootloader", "QK_BOOT": "Bootloader", "QK_RBT": "Reboot", "EE_CLR": "Clear EEPROM",
        "DB_TOGG": "Debug", "KC_GESC": "Esc `", "MAGIC_TOGGLE_NKRO": "NKRO", "NK_TOGG": "NKRO",
        "GU_TOGG": "Win Lock",
        "RGB_TOG": "RGB ⏻", "RGB_MOD": "RGB Mode +", "RGB_RMOD": "RGB Mode −",
        "RGB_HUI": "Hue +", "RGB_HUD": "Hue −", "RGB_SAI": "Sat +", "RGB_SAD": "Sat −",
        "RGB_VAI": "Bright +", "RGB_VAD": "Bright −", "RGB_SPI": "Speed +", "RGB_SPD": "Speed −",
        "BL_TOGG": "BL ⏻", "BL_INC": "BL +", "BL_DEC": "BL −", "BL_STEP": "BL Step",
        "KC_LSPO": "Shift (", "KC_RSPC": "Shift )", "KC_SFTENT": "Shift ⏎",
    ]

    /// US-layout shifted characters, so Shift+1 shows as "!".
    private static let shiftedNames: [String: String] = [
        "KC_1": "!", "KC_2": "@", "KC_3": "#", "KC_4": "$", "KC_5": "%", "KC_6": "^", "KC_7": "&",
        "KC_8": "*", "KC_9": "(", "KC_0": ")", "KC_MINS": "_", "KC_EQL": "+", "KC_LBRC": "{",
        "KC_RBRC": "}", "KC_BSLS": "|", "KC_SCLN": ":", "KC_QUOT": "\"", "KC_GRV": "~",
        "KC_COMM": "<", "KC_DOT": ">", "KC_SLSH": "?",
    ]

    /// Keycap label for a QMK identifier such as `KC_SCLN`.
    static func displayName(forName name: String) -> String {
        if let friendly = friendlyNames[name] { return friendly }
        if name.hasPrefix("KC_P"), name.count == 5, let digit = name.last, digit.isNumber {
            return "Num \(digit)"
        }
        if name.hasPrefix("KC_") { return String(name.dropFirst(3)) }
        return name.replacingOccurrences(of: "_", with: " ")
    }

    private static func displayName(forBasic code: UInt16, table: Table) -> String {
        guard let name = table.byteToName[code] else { return String(format: "0x%02X", code) }
        return displayName(forName: name)
    }

    private static let modSymbols: [(bit: UInt16, symbol: String)] = [
        (0x01, "⌃"), (0x04, "⌥"), (0x02, "⇧"), (0x08, "⌘"),
    ]

    private static func modText(_ bits: UInt16) -> String {
        modSymbols.filter { bits & $0.bit != 0 }.map(\.symbol).joined()
    }

    /// Short keycap text for a layer key: `Fn1` for hold-for-layer, and so on.
    static func displayName(for op: LayerOp, layer: Int) -> String {
        switch op {
        case .momentary: return "Fn→L\(layer)"
        case .toggle: return "TG \(layer)"
        case .to: return "→ L\(layer)"
        case .defaultLayer: return "DF \(layer)"
        case .oneShot: return "OSL \(layer)"
        case .tapToggle: return "TT \(layer)"
        }
    }

    /// Keycap label for a keycode value: characters and symbols instead of QMK names.
    static func displayLabel(for value: UInt16, table: Table,
                             customKeycodes: [KeyboardDefinition.CustomKeycode]) -> String {
        // Custom keycodes from the definition already carry readable names.
        if let custom = customKeycode(value, table: table, customKeycodes: customKeycodes) {
            return custom
        }
        if let name = table.byteToName[value] { return displayName(forName: name) }

        // Modifier + key, e.g. ⌃C. Shift-only with a symbol becomes the shifted character.
        if (0x0100...0x1FFF).contains(value) {
            let key = value & 0x00FF
            let modBits = (value >> 8) & 0x0F
            if modBits == 0x02, let name = table.byteToName[key], let shifted = shiftedNames[name] {
                return shifted
            }
            return modText(modBits) + displayName(forBasic: key, table: table)
        }
        if let (mods, key) = table.decodeModTap(value) {
            return "\(displayName(forBasic: key, table: table))/\(modText(mods))"
        }
        if let (layer, key) = table.decodeLayerTap(value) {
            return "\(displayName(forBasic: key, table: table))/Fn→L\(layer)"
        }
        if let (op, layer) = table.decodeLayerOp(value) {
            return displayName(for: op, layer: layer)
        }
        return label(for: value, table: table, customKeycodes: customKeycodes)
    }
}
