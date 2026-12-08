import Foundation

/// High-level VIA protocol operations (verified against the official VIA web app source).
struct VIAProtocol {
    // Command ids
    static let getProtocolVersion: UInt8 = 0x01
    static let getKeyboardValue: UInt8 = 0x02
    static let setKeyboardValue: UInt8 = 0x03
    static let dynamicKeymapGetKeycode: UInt8 = 0x04
    static let dynamicKeymapSetKeycode: UInt8 = 0x05
    static let customMenuSetValue: UInt8 = 0x07
    static let customMenuGetValue: UInt8 = 0x08
    static let customMenuSave: UInt8 = 0x09
    static let eepromReset: UInt8 = 0x0a
    static let bootloaderJump: UInt8 = 0x0b
    static let dynamicKeymapGetLayerCount: UInt8 = 0x11
    static let dynamicKeymapGetBuffer: UInt8 = 0x12
    static let dynamicKeymapSetBuffer: UInt8 = 0x13

    static let protocolAlpha = 7
    static let protocolBeta = 8
    static let protocolGamma = 9

    let keyboard: VIAKeyboard

    init(_ keyboard: VIAKeyboard) {
        self.keyboard = keyboard
    }

    private func send(_ cmd: UInt8, _ args: [UInt8] = []) async throws -> [UInt8] {
        try await keyboard.command(cmd, args: args)
    }

    // MARK: - Version & layers

    func getProtocolVersion() async throws -> Int {
        let res = try await send(Self.getProtocolVersion)
        // Response: [cmd, versionHi, versionLo, ...]
        guard res.count >= 3 else { throw VIAError.badResponse(command: Self.getProtocolVersion, response: res) }
        return (Int(res[1]) << 8) | Int(res[2])
    }

    /// Milliseconds since the keyboard started (VIA keyboard value 0x01).
    func getUptime() async throws -> UInt32 {
        let res = try await send(Self.getKeyboardValue, [0x01])
        guard res.count >= 6, res[0] == Self.getKeyboardValue, res[1] == 0x01 else {
            throw VIAError.badResponse(command: Self.getKeyboardValue, response: res)
        }
        return UInt32(res[2]) << 24 | UInt32(res[3]) << 16 | UInt32(res[4]) << 8 | UInt32(res[5])
    }

    func getLayerCount() async throws -> Int {
        let version = (try? await getProtocolVersion()) ?? 0
        guard version >= Self.protocolBeta else { return 4 }
        let res = try await send(Self.dynamicKeymapGetLayerCount)
        return res.count >= 2 ? Int(res[1]) : 4  // [cmd, count, ...]
    }

    // MARK: - Keymap

    /// Read one full layer via DYNAMIC_KEYMAP_GET_BUFFER (protocol >= beta).
    /// Keycodes are stored big-endian: high byte first.
    func readLayer(matrixRows: Int, matrixCols: Int, layer: Int) async throws -> [UInt16] {
        let length = matrixRows * matrixCols
        let maxPartial = 14 // 14 keycodes * 2 bytes = 28 byte max payload
        var keymap = [UInt16](repeating: 0, count: length)
        var remaining = length
        var read = 0
        while remaining > 0 {
            let chunk = min(remaining, maxPartial)
            let offset = layer * length * 2 + 2 * (length - remaining)
            let res = try await send(Self.dynamicKeymapGetBuffer,
                                     [UInt8(offset >> 8), UInt8(offset & 0xFF), UInt8(chunk * 2)])
            // Response layout: [cmd, offsetHi, offsetLo, size, data...]
            guard res.count >= 4 + chunk * 2 else {
                throw VIAError.badResponse(command: Self.dynamicKeymapGetBuffer, response: res)
            }
            for i in 0..<chunk {
                let hi = Int(res[4 + i * 2])
                let lo = Int(res[4 + i * 2 + 1])
                keymap[read + i] = UInt16((hi << 8) | lo)
            }
            read += chunk
            remaining -= chunk
        }
        return keymap
    }

    /// Write a single keycode with DYNAMIC_KEYMAP_SET_KEYCODE.
    func setKey(layer: Int, row: Int, col: Int, value: UInt16) async throws {
        _ = try await send(Self.dynamicKeymapSetKeycode,
                           [UInt8(layer), UInt8(row), UInt8(col),
                            UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    /// Read a single keycode with DYNAMIC_KEYMAP_GET_KEYCODE (slow path / alpha protocol).
    func getKey(layer: Int, row: Int, col: Int) async throws -> UInt16 {
        let res = try await send(Self.dynamicKeymapGetKeycode,
                                 [UInt8(layer), UInt8(row), UInt8(col)])
        // Response layout: [cmd, layer, row, col, keyHi, keyLo, ...]
        guard res.count >= 6 else { throw VIAError.badResponse(command: Self.dynamicKeymapGetKeycode, response: res) }
        return UInt16((Int(res[4]) << 8) | Int(res[5]))
    }

    /// Write an entire keymap (all layers) with DYNAMIC_KEYMAP_SET_BUFFER.
    func writeKeymap(_ layers: [[UInt16]]) async throws {
        var bytes: [UInt8] = []
        for layer in layers {
            for key in layer {
                bytes.append(UInt8(key >> 8))
                bytes.append(UInt8(key & 0xFF))
            }
        }
        var offset = 0
        while offset < bytes.count {
            let chunk = min(28, bytes.count - offset)
            let slice = Array(bytes[offset..<(offset + chunk)])
            _ = try await send(Self.dynamicKeymapSetBuffer,
                               [UInt8(offset >> 8), UInt8(offset & 0xFF), UInt8(chunk)] + slice)
            offset += chunk
        }
    }

    // MARK: - Custom menus (lighting etc.)

    /// Get a custom menu value. `expectedLength` is the number of data bytes
    /// (1 for range/dropdown, 2 for color). Returns the N value bytes after the header.
    func getCustomMenuValue(channel: Int, command: Int, expectedLength: Int) async throws -> [UInt8] {
        let res = try await send(Self.customMenuGetValue, [UInt8(channel), UInt8(command)])
        // Response layout: [cmd, channel, valueId, value...]
        guard res.count >= 3 + expectedLength else {
            throw VIAError.badResponse(command: Self.customMenuGetValue, response: res)
        }
        return Array(res[3..<(3 + expectedLength)])
    }

    func setCustomMenuValue(channel: Int, command: Int, values: [UInt8], save: Bool = true) async throws {
        _ = try await send(Self.customMenuSetValue, [UInt8(channel), UInt8(command)] + values)
        if save {
            _ = try await send(Self.customMenuSave, [UInt8(channel)])
        }
    }

    // MARK: - Utilities

    func resetEEPROM() async throws {
        _ = try await send(Self.eepromReset)
    }

    func jumpToBootloader() async throws {
        _ = try await send(Self.bootloaderJump)
    }
}
