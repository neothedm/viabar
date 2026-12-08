import Foundation

// MARK: - JSON value (definition files are polymorphic in places)

enum JSONValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .string(""); return }
        if let v = try? c.decode(Bool.self) { self = .bool(v); return }
        if let v = try? c.decode(Double.self) { self = .number(v); return }
        if let v = try? c.decode(String.self) { self = .string(v); return }
        if let v = try? c.decode([JSONValue].self) { self = .array(v); return }
        if let v = try? c.decode([String: JSONValue].self) { self = .object(v); return }
        self = .string("")
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    var stringValue: String? { if case .string(let v) = self { return v }; return nil }
    var intValue: Int? { if case .number(let v) = self { return Int(v) }; return nil }
    var arrayValue: [JSONValue]? { if case .array(let v) = self { return v }; return nil }
    var objectValue: [String: JSONValue]? { if case .object(let v) = self { return v }; return nil }

    /// Parse a hex id string like "0x342d" or a decimal string.
    var parsedInt: Int? {
        if let n = intValue { return Int(n) }
        if let s = stringValue {
            if s.lowercased().hasPrefix("0x") { return Int(s.dropFirst(2), radix: 16) }
            return Int(s, radix: 10)
        }
        return nil
    }
}

// MARK: - Definition

struct KeyboardDefinition {
    let name: String
    let vendorID: Int
    let productID: Int
    let keycodeModules: [String]
    let menus: [MenuSection]
    let customKeycodes: [CustomKeycode]
    let matrixRows: Int
    let matrixCols: Int
    let layout: ParsedLayout

    struct CustomKeycode: Codable, Equatable {
        let name: String
        let title: String?
        let shortName: String?
        var display: String { shortName ?? name }
    }

    static func load(data: Data) throws -> KeyboardDefinition {
        let raw = try JSONDecoder().decode(RawDefinition.self, from: data)
        guard let vendorID = raw.vendorId?.parsedInt,
              let productID = raw.productId?.parsedInt else {
            throw NSError(domain: "ViaBar", code: 1, userInfo: [NSLocalizedDescriptionKey: "Definition missing vendorId/productId"])
        }
        let menus: [MenuSection]
        if let rawMenus = raw.menus?.arrayValue {
            menus = rawMenus.map { MenuSection(from: $0) }
        } else {
            menus = []
        }
        let layout = try KLEParser.parse(keymap: raw.layouts?.keymap ?? .array([]))
        return KeyboardDefinition(
            name: raw.name ?? "Unknown",
            vendorID: vendorID,
            productID: productID,
            keycodeModules: raw.keycodes?.arrayValue?.compactMap(\.stringValue) ?? [],
            menus: menus,
            customKeycodes: raw.customKeycodes ?? [],
            matrixRows: raw.matrix?.rows ?? 8,
            matrixCols: raw.matrix?.cols ?? 8,
            layout: layout
        )
    }

    private struct RawDefinition: Codable {
        let name: String?
        let vendorId: JSONValue?
        let productId: JSONValue?
        let keycodes: JSONValue?
        let menus: JSONValue?
        let customKeycodes: [CustomKeycode]?
        let matrix: Matrix?
        let layouts: Layouts?
    }

    private struct Matrix: Codable {
        let rows: Int
        let cols: Int
    }

    private struct Layouts: Codable {
        let keymap: JSONValue?
    }
}

// MARK: - Menu model (v2 "menus" style, flattened for rendering)

struct MenuSection {
    enum Kind {
        case group(label: String, children: [MenuSection])
        case leaf(label: String, type: String, id: String?, channel: Int?, command: Int?,
                  range: (min: Int, max: Int)?,
                  dropdown: [(name: String, value: Int)]?,
                  showIf: String?)
    }

    let kind: Kind

    init(from value: JSONValue) {
        guard let obj = value.objectValue else {
            kind = .group(label: "", children: [])
            return
        }
        let label = obj["label"]?.stringValue ?? ""
        let type = obj["type"]?.stringValue
        let showIf = obj["showIf"]?.stringValue
        let content = obj["content"]

        if type == nil {
            // Group node: content is an array of children.
            var children: [MenuSection] = []
            if let arr = content?.arrayValue {
                children = arr.map { MenuSection(from: $0) }
            }
            kind = .group(label: label, children: children)
            return
        }

        // Leaf node.
        var id: String?
        var channel: Int?
        var command: Int?
        if let arr = content?.arrayValue, arr.count >= 3 {
            id = arr[0].stringValue
            channel = arr[1].intValue
            command = arr[2].intValue
        } else if let s = content?.stringValue {
            id = s
        }

        var range: (min: Int, max: Int)?
        var dropdown: [(name: String, value: Int)]?
        if let options = obj["options"] {
            switch type {
            case "range":
                if let arr = options.arrayValue, arr.count == 2,
                   let mn = arr[0].intValue, let mx = arr[1].intValue {
                    range = (mn, mx)
                }
            case "dropdown":
                if let arr = options.arrayValue {
                    dropdown = arr.compactMap { pair in
                        guard let pair = pair.arrayValue, pair.count == 2,
                              let name = pair[0].stringValue, let value = pair[1].intValue else { return nil }
                        return (name, value)
                    }
                }
            default:
                break
            }
        }

        kind = .leaf(label: label, type: type ?? "range", id: id, channel: channel,
                     command: command, range: range, dropdown: dropdown, showIf: showIf)
    }

    /// Recursively flatten leaf items.
    func flattenLeaves(into result: inout [MenuSection]) {
        switch kind {
        case .group(_, let children):
            for child in children { child.flattenLeaves(into: &result) }
        case .leaf:
            result.append(self)
        }
    }
}

/// Evaluate a v2 `showIf` expression against current values.
/// Supports: "{id} != N", "{id} == N", joined with " && ".
func evaluateShowIf(_ expression: String, values: [String: [UInt8]]) -> Bool {
    var expr = expression
    // Substitute {id} placeholders.
    let pattern = try! NSRegularExpression(pattern: #"\{([^}]+)\}"#)
    var result = ""
    var lastEnd = expr.startIndex
    for match in pattern.matches(in: expr, range: NSRange(expr.startIndex..., in: expr)) {
        guard let range = Range(match.range, in: expr),
              let nameRange = Range(match.range(at: 1), in: expr) else { continue }
        result += expr[lastEnd..<range.lowerBound]
        let id = String(expr[nameRange])
        let value = values[id]?.first.map { String($0) } ?? "0"
        result += value
        lastEnd = range.upperBound
    }
    result += expr[lastEnd...]
    expr = result

    // Evaluate "a != b && c == d" style.
    for clause in expr.components(separatedBy: "&&") {
        let trimmed = clause.trimmingCharacters(in: .whitespaces)
        if trimmed.contains("!=") {
            let parts = trimmed.components(separatedBy: "!=")
            guard parts.count == 2,
              let lhs = Int(parts[0].trimmingCharacters(in: .whitespaces)),
              let rhs = Int(parts[1].trimmingCharacters(in: .whitespaces)) else { continue }
            if lhs == rhs { return false }
        } else if trimmed.contains("==") {
            let parts = trimmed.components(separatedBy: "==")
            guard parts.count == 2,
              let lhs = Int(parts[0].trimmingCharacters(in: .whitespaces)),
              let rhs = Int(parts[1].trimmingCharacters(in: .whitespaces)) else { continue }
            if lhs != rhs { return false }
        }
    }
    return true
}
