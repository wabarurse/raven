import Foundation

/// Any JSON value, decoded without failing: what the tolerant wire types read their fields from. A field of the wrong type is
/// a missing field to the accessors below, never an error, so a line the contract does not know about cannot crash the client.
/// Numbers may arrive as strings ("12.5"): the model that writes the ops sometimes quotes them, and a failed draw is only
/// told to the agent with its next question.
public indirect enum JSONValue: Equatable, Decodable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  public init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() { self = .null }
    else if let v = try? c.decode(Bool.self) { self = .bool(v) }
    else if let v = try? c.decode(Double.self) { self = .number(v) }
    else if let v = try? c.decode(String.self) { self = .string(v) }
    else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
    else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
    else { self = .null }
  }

  /// One line of the stream as a value; nil when it is not JSON.
  public static func parse(_ data: Data) -> JSONValue? {
    try? JSONDecoder().decode(JSONValue.self, from: data)
  }

  public subscript(key: String) -> JSONValue? {
    if case .object(let o) = self { return o[key] }
    return nil
  }

  public var object: [String: JSONValue]? {
    if case .object(let o) = self { return o }
    return nil
  }

  public var array: [JSONValue]? {
    if case .array(let a) = self { return a }
    return nil
  }

  public var string: String? {
    if case .string(let s) = self { return s }
    return nil
  }

  public var bool: Bool? {
    if case .bool(let b) = self { return b }
    return nil
  }

  /// A number, or a string that holds one. NaN and infinities are returned as they are: the interpreter refuses them.
  public var double: Double? {
    switch self {
    case .number(let v): return v
    case .string(let s): return Double(s.trimmingCharacters(in: .whitespaces))
    default: return nil
    }
  }

  /// A whole number (a fractional one is cut); nil when it does not fit an Int.
  public var int: Int? {
    guard let v = double, v.isFinite, abs(v) < 1e15 else { return nil }
    return Int(v)
  }
}
