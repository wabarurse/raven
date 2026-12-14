import Foundation

public enum ProtoFailure: Error, Equatable, CustomStringConvertible {
  case truncated
  case badWireType(Int)
  case badVarint
  case missingField(Int)

  public var description: String {
    switch self {
    case .truncated: return "protobuf data is cut short"
    case .badWireType(let t): return "protobuf wire type \(t) is not supported"
    case .badVarint: return "protobuf varint is longer than 10 bytes"
    case .missingField(let n): return "protobuf field \(n) is missing"
    }
  }
}

/// One field of a protobuf message: a field number and a value of one of the four wire shapes a `.goodnotes` file uses.
public struct ProtoField {
  public enum Value {
    case varint(UInt64)
    case fixed64(UInt64)
    case bytes([UInt8])
    case fixed32(UInt32)
  }

  public let number: Int
  public let value: Value
}

/// A parsed protobuf message: every field in order, with typed lookups. A schema-less reader: Goodnotes' schema is not published, so each caller names the
/// field numbers it knows and ignores the rest (they stay available through `fields`).
public struct ProtoMessage {
  public let fields: [ProtoField]

  public init(_ bytes: [UInt8]) throws {
    var fields: [ProtoField] = []
    var r = ProtoCursor(bytes)
    while !r.atEnd {
      let key = try r.varint()
      let number = Int(key >> 3)
      switch Int(key & 7) {
      case 0: fields.append(ProtoField(number: number, value: .varint(try r.varint())))
      case 1: fields.append(ProtoField(number: number, value: .fixed64(try r.fixed64())))
      case 2:
        let length = Int(try r.varint())
        fields.append(ProtoField(number: number, value: .bytes(try r.take(length))))
      case 5: fields.append(ProtoField(number: number, value: .fixed32(try r.fixed32())))
      case let t: throw ProtoFailure.badWireType(t)
      }
    }
    self.fields = fields
  }

  public func has(_ number: Int) -> Bool { fields.contains { $0.number == number } }

  public func varint(_ number: Int) -> UInt64? {
    for f in fields where f.number == number { if case .varint(let v) = f.value { return v } }
    return nil
  }

  public func bytes(_ number: Int) -> [UInt8]? {
    for f in fields where f.number == number { if case .bytes(let v) = f.value { return v } }
    return nil
  }

  public func string(_ number: Int) -> String? { bytes(number).map { String(decoding: $0, as: UTF8.self) } }

  public func message(_ number: Int) throws -> ProtoMessage? { try bytes(number).map { try ProtoMessage($0) } }

  public func messages(_ number: Int) throws -> [ProtoMessage] {
    try fields.compactMap { f in
      if f.number == number, case .bytes(let v) = f.value { return try ProtoMessage(v) }
      return nil
    }
  }

  public func float(_ number: Int) -> Float? {
    for f in fields where f.number == number { if case .fixed32(let v) = f.value { return Float(bitPattern: v) } }
    return nil
  }

  public func double(_ number: Int) -> Double? {
    for f in fields where f.number == number { if case .fixed64(let v) = f.value { return Double(bitPattern: v) } }
    return nil
  }

  /// The field numbers present, ascending and unique (for reporting what a record holds).
  public var numbers: [Int] { Array(Set(fields.map { $0.number })).sorted() }

  /// A file of length-prefixed messages (a varint byte count, then that many bytes), as `notes/<id>` and `index.*.pb` are.
  public static func delimited(_ bytes: [UInt8]) throws -> [[UInt8]] {
    var r = ProtoCursor(bytes)
    var out: [[UInt8]] = []
    while !r.atEnd { out.append(try r.take(Int(try r.varint()))) }
    return out
  }
}

/// A read position in a byte array.
struct ProtoCursor {
  let bytes: [UInt8]
  var offset = 0

  init(_ bytes: [UInt8]) { self.bytes = bytes }

  var atEnd: Bool { offset >= bytes.count }

  mutating func varint() throws -> UInt64 {
    var result: UInt64 = 0
    var shift: UInt64 = 0
    while true {
      guard offset < bytes.count else { throw ProtoFailure.truncated }
      let b = bytes[offset]
      offset += 1
      result |= UInt64(b & 0x7F) << shift
      if b < 0x80 { return result }
      shift += 7
      if shift > 63 { throw ProtoFailure.badVarint }
    }
  }

  mutating func take(_ n: Int) throws -> [UInt8] {
    guard n >= 0, offset + n <= bytes.count else { throw ProtoFailure.truncated }
    defer { offset += n }
    return Array(bytes[offset..<(offset + n)])
  }

  mutating func fixed32() throws -> UInt32 {
    guard offset + 4 <= bytes.count else { throw ProtoFailure.truncated }
    defer { offset += 4 }
    return (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << UInt32(8 * $1) }
  }

  mutating func fixed64() throws -> UInt64 {
    guard offset + 8 <= bytes.count else { throw ProtoFailure.truncated }
    defer { offset += 8 }
    return (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[offset + $1]) << UInt64(8 * $1) }
  }
}
