import Foundation

/// JSON value used by the portable `.burn` format.
///
/// The format is handled as plain values instead of `Codable` models so every key can be allowlisted,
/// bounded and reported, and so the canonical text matches `windows/ui/src/lib/burnFile/json.ts` byte for byte.
indirect enum BurnJSON: Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([BurnJSON])
    case object([String: BurnJSON])

    var objectValue: [String: BurnJSON]? {
        if case let .object(value) = self { return value }
        return nil
    }

    var arrayValue: [BurnJSON]? {
        if case let .array(value) = self { return value }
        return nil
    }

    var stringValue: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    var numberValue: Double? {
        if case let .number(value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case let .bool(value) = self { return value }
        return nil
    }

    /// Short type name used in diagnostics.
    var typeName: String {
        switch self {
        case .null: "null"
        case .bool: "boolean"
        case .number: "number"
        case .string: "string"
        case .array: "array"
        case .object: "object"
        }
    }
}

extension BurnJSON {
    /// Parses untrusted bytes. Size and nesting depth are checked before the parser sees the data.
    static func parse(_ data: Data, maxBytes: Int, maxDepth: Int) throws -> BurnJSON {
        guard data.count <= maxBytes else {
            throw BurnFileError(.tooLarge, path: "", message: "File is larger than \(maxBytes) bytes.")
        }
        let depth = scanDepth(data)
        guard depth <= maxDepth else {
            throw BurnFileError(.tooDeep, path: "", message: "JSON nests deeper than \(maxDepth) levels.")
        }
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw BurnFileError(.invalidJSON, path: "", message: "Not valid JSON.")
        }
        return try from(raw)
    }

    /// Converts the output of `JSONEncoder` / `JSONSerialization` (trusted, already in memory).
    static func from(_ raw: Any) throws -> BurnJSON {
        switch raw {
        case is NSNull:
            return .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            let value = number.doubleValue
            guard value.isFinite else {
                throw BurnFileError(.invalidJSON, path: "", message: "Number out of range.")
            }
            return .number(value)
        case let string as String:
            return .string(string)
        case let array as [Any]:
            return .array(try array.map(from))
        case let object as [String: Any]:
            var result: [String: BurnJSON] = [:]
            for (key, value) in object {
                result[key] = try from(value)
            }
            return .object(result)
        default:
            throw BurnFileError(.invalidJSON, path: "", message: "Unsupported JSON value.")
        }
    }

    /// Deepest bracket nesting outside of strings. Runs before parsing so hostile input can't exhaust the stack.
    static func scanDepth(_ data: Data) -> Int {
        var depth = 0
        var maxDepth = 0
        var inString = false
        var escaped = false
        for byte in data {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == 0x5C {
                    escaped = true
                } else if byte == 0x22 {
                    inString = false
                }
                continue
            }
            switch byte {
            case 0x22:
                inString = true
            case 0x5B, 0x7B:
                depth += 1
                maxDepth = max(maxDepth, depth)
            case 0x5D, 0x7D:
                depth -= 1
            default:
                break
            }
        }
        return maxDepth
    }
}

// MARK: - Canonical text

extension BurnJSON {
    /// Canonical pretty text: keys sorted by UTF-16 code units, two-space indent, trailing newline.
    /// Identical to `encodeBurnJson` on Windows, so exports from both systems are byte-equal.
    func canonicalText() -> String {
        var out = ""
        Self.write(self, indent: 0, into: &out)
        out += "\n"
        return out
    }

    func canonicalData() -> Data {
        Data(canonicalText().utf8)
    }

    private static func write(_ value: BurnJSON, indent: Int, into out: inout String) {
        switch value {
        case .null:
            out += "null"
        case let .bool(flag):
            out += flag ? "true" : "false"
        case let .number(number):
            out += formatNumber(number)
        case let .string(string):
            writeString(string, into: &out)
        case let .array(items):
            if items.isEmpty {
                out += "[]"
                return
            }
            out += "[\n"
            for (index, item) in items.enumerated() {
                out += String(repeating: "  ", count: indent + 1)
                write(item, indent: indent + 1, into: &out)
                if index < items.count - 1 { out += "," }
                out += "\n"
            }
            out += String(repeating: "  ", count: indent) + "]"
        case let .object(object):
            if object.isEmpty {
                out += "{}"
                return
            }
            out += "{\n"
            let keys = object.keys.sorted(by: BurnText.utf16Less)
            for (index, key) in keys.enumerated() {
                out += String(repeating: "  ", count: indent + 1)
                writeString(key, into: &out)
                out += ": "
                write(object[key]!, indent: indent + 1, into: &out)
                if index < keys.count - 1 { out += "," }
                out += "\n"
            }
            out += String(repeating: "  ", count: indent) + "}"
        }
    }

    /// Integers print without a fraction; other values are rounded to 4 decimals by the sanitizers,
    /// which keeps Swift's and JavaScript's shortest representations identical.
    static func formatNumber(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 {
            return String(Int64(value))
        }
        return "\(value)"
    }

    private static func writeString(_ string: String, into out: inout String) {
        out += "\""
        for unit in string.unicodeScalars {
            switch unit {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if unit.value < 0x20 {
                    out += String(format: "\\u%04x", unit.value)
                } else {
                    out.unicodeScalars.append(unit)
                }
            }
        }
        out += "\""
    }
}
