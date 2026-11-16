// A small JSON value that keeps what the keyset rules need and Foundation's `Any` loses:
// integers apart from floats (SPEC.md §1, `650000.5` → bad_keyset), booleans apart from 0/1,
// and object member order for writing. Parsing is Foundation's JSONDecoder (members of a parsed
// object come back sorted by key; `650000.0` reads as an integer, which SPEC.md §1 allows).
import Foundation

private struct AnyKey: CodingKey {
    let stringValue: String
    init(stringValue: String) { self.stringValue = stringValue }
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
}

public enum JSONValue: Equatable, Sendable, CustomStringConvertible {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([(String, JSONValue)])

    /// Parse JSON text (any top-level value). Syntax errors throw `code`.
    ///
    /// This uses `JSONDecoder`, not `JSONSerialization`: on Apple platforms JSONSerialization drops
    /// a leading U+FEFF inside string values (`"\ufeffpw"` → `"pw"`), which would change a
    /// password vector, a file name or any carried-over keyset field.
    public static func parse(_ data: Data, code: ErrorCode) throws -> JSONValue {
        do {
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw fail(code, "not JSON")
        }
    }

    public static func parse(_ text: String, code: ErrorCode) throws -> JSONValue {
        try parse(Data(text.utf8), code: code)
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let m) = self { return m.first(where: { $0.0 == key })?.1 }
        return nil
    }

    public var objectValue: [(String, JSONValue)]? { if case .object(let m) = self { return m }; return nil }
    public var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    /// Only a JSON integer (never a float, never a boolean).
    public var intValue: Int64? { if case .int(let i) = self { return i }; return nil }

    /// A copy with `key` set (replaced in place, or appended).
    public func setting(_ key: String, _ value: JSONValue) -> JSONValue {
        guard case .object(var m) = self else { return self }
        if let i = m.firstIndex(where: { $0.0 == key }) { m[i].1 = value } else { m.append((key, value)) }
        return .object(m)
    }

    /// Object equality ignores member order.
    public static func == (a: JSONValue, b: JSONValue) -> Bool {
        switch (a, b) {
        case (.null, .null): return true
        case let (.bool(x), .bool(y)): return x == y
        case let (.int(x), .int(y)): return x == y
        case let (.double(x), .double(y)): return x == y
        case let (.int(x), .double(y)), let (.double(y), .int(x)): return Double(x) == y
        case let (.string(x), .string(y)): return x.utf8.elementsEqual(y.utf8)
        case let (.array(x), .array(y)): return x == y
        case let (.object(x), .object(y)):
            guard x.count == y.count else { return false }
            for (k, v) in x {
                guard let w = y.first(where: { $0.0.utf8.elementsEqual(k.utf8) })?.1, w == v else { return false }
            }
            return true
        default: return false
        }
    }

    /// Compact JSON text, members in order.
    public var jsonString: String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .double(let d): return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : "\(d)"
        case .string(let s): return Bytes.jsonQuote(s)
        case .array(let a): return "[" + a.map(\.jsonString).joined(separator: ",") + "]"
        case .object(let m): return "{" + m.map { Bytes.jsonQuote($0.0) + ":" + $0.1.jsonString }.joined(separator: ",") + "}"
        }
    }

    public var description: String { jsonString }
}

extension JSONValue: Decodable {
    public init(from decoder: Decoder) throws {
        if let c = try? decoder.container(keyedBy: AnyKey.self) {
            self = .object(try c.allKeys.sorted { $0.stringValue < $1.stringValue }.map { ($0.stringValue, try c.decode(JSONValue.self, forKey: $0)) })
        } else if var a = try? decoder.unkeyedContainer() {
            var out = [JSONValue]()
            while !a.isAtEnd { out.append(try a.decode(JSONValue.self)) }
            self = .array(out)
        } else {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() {
                self = .null
            } else if let b = try? c.decode(Bool.self) {
                self = .bool(b)
            } else if let i = try? c.decode(Int64.self) {
                self = .int(i)
            } else if let d = try? c.decode(Double.self) {
                self = .double(d)
            } else {
                self = .string(try c.decode(String.self))
            }
        }
    }
}
