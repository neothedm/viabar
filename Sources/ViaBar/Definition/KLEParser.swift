import Foundation

/// A key placed on the grid, in KLE coordinate units.
struct PlacedKey: Identifiable {
    let id: Int          // index into the layout
    let row: Int
    let col: Int
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    let colorRole: ColorRole
    let legendTop: String? // main label (first line of the KLE legend)

    enum ColorRole: Equatable { case alpha, mod, accent }
}

struct ParsedLayout {
    let keys: [PlacedKey]
    let width: Double
    let height: Double
}

/// Simplified KLE parser covering the constructs used by VIA definitions:
/// x/y offsets, w/h sizes, color ("c"), and "row,col" legends.
/// (Rotation, groups, and decals are not needed for Split70-style layouts.)
enum KLEParser {
    static func parse(keymap: JSONValue) throws -> ParsedLayout {
        guard let rows = keymap.arrayValue else {
            throw NSError(domain: "ViaBar", code: 2, userInfo: [NSLocalizedDescriptionKey: "layouts.keymap missing or malformed"])
        }

        struct State {
            var x: Double = 0
            var y: Double = 0
            var w: Double = 1
            var h: Double = 1
            var c: String = "#cccccc"
        }

        // Intermediate: (key data, color)
        struct RawKey {
            let row: Int
            let col: Int
            var x: Double
            var y: Double
            var w: Double
            var h: Double
            let color: String
            let legendTop: String?
        }

        var state = State()
        var rawKeys: [RawKey] = []
        var keyIndex = 0

        for row in rows {
            guard let elems = row.arrayValue else { continue }
            state.x = 0
            for elem in elems {
                if let obj = elem.objectValue {
                    if let v = obj["x"]?.doubleValueCompat { state.x += v }
                    if let v = obj["y"]?.doubleValueCompat { state.y += v }
                    if let v = obj["w"]?.doubleValueCompat { state.w = v }
                    if let v = obj["h"]?.doubleValueCompat { state.h = v }
                    if let v = obj["rx"]?.doubleValueCompat { state.y = v; state.x += 0 } // rx/ry rare; treat as y set
                    if let v = obj["ry"]?.doubleValueCompat { state.y = v }
                    if let v = obj["c"]?.stringValue { state.c = v }
                } else if let label = elem.stringValue {
                    let lines = label.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                    // First legend line is "row,col" per the KLE convention.
                    var rowIdx = -1
                    var colIdx = -1
                    if let pair = lines.first, pair.contains(","), !pair.isEmpty {
                        let parts = pair.components(separatedBy: ",")
                        if parts.count == 2, let r = Int(parts[0]), let c = Int(parts[1]) {
                            rowIdx = r
                            colIdx = c
                        }
                    }
                    if rowIdx >= 0 {
                        rawKeys.append(RawKey(row: rowIdx, col: colIdx,
                                              x: state.x, y: state.y, w: state.w, h: state.h,
                                              color: state.c,
                                              legendTop: lines.first(where: { !$0.isEmpty && !$0.contains(",") })))
                        keyIndex += 1
                    }
                    state.x += state.w
                    state.w = 1
                    state.h = 1
                }
            }
            state.y += 1
        }

        // Color roles: most common color = alpha, second = mod, third = accent.
        var colorCounts: [String: Int] = [:]
        for key in rawKeys { colorCounts[key.color, default: 0] += 1 }
        let sortedColors = colorCounts.sorted { $0.value > $1.value }.map(\.key)
        func role(for color: String) -> PlacedKey.ColorRole {
            switch sortedColors.firstIndex(of: color) {
            case 0: return .alpha
            case 1: return .mod
            case 2: return .accent
            default: return .alpha
            }
        }

        let minX = rawKeys.map(\.x).min() ?? 0
        let minY = rawKeys.map(\.y).min() ?? 0
        let maxX = rawKeys.map { $0.x + $0.w }.max() ?? 1
        let maxY = rawKeys.map { $0.y + $0.h }.max() ?? 1

        let keys = rawKeys.enumerated().map { idx, key in
            PlacedKey(id: idx, row: key.row, col: key.col,
                      x: key.x - minX, y: key.y - minY,
                      w: key.w, h: key.h,
                      colorRole: role(for: key.color),
                      legendTop: key.legendTop)
        }
        return ParsedLayout(keys: keys, width: maxX - minX, height: maxY - minY)
    }
}

extension JSONValue {
    var doubleValueCompat: Double? {
        if case .number(let v) = self { return v }
        if case .string(let s) = self { return Double(s) }
        return nil
    }
}
