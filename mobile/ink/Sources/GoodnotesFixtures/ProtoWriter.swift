import Foundation

/// Writes protobuf messages for the fixtures: the writer side of `ProtoMessage`.
public struct ProtoWriter {
  public private(set) var bytes: [UInt8] = []
  public init() {}

  public mutating func varintValue(_ v: UInt64) {
    var v = v
    while v >= 0x80 {
      bytes.append(UInt8(v & 0x7F) | 0x80)
      v >>= 7
    }
    bytes.append(UInt8(v))
  }

  public mutating func varint(_ field: Int, _ v: UInt64) {
    varintValue(UInt64(field) << 3)
    varintValue(v)
  }

  public mutating func bytes(_ field: Int, _ b: [UInt8]) {
    varintValue(UInt64(field) << 3 | 2)
    varintValue(UInt64(b.count))
    bytes += b
  }

  public mutating func string(_ field: Int, _ s: String) { bytes(field, Array(s.utf8)) }
  public mutating func message(_ field: Int, _ build: (inout ProtoWriter) -> Void) {
    var w = ProtoWriter()
    build(&w)
    bytes(field, w.bytes)
  }

  /// A float field as protobuf (proto3) writes it: a zero is the default and is left out of the message, as in the real files.
  public mutating func float(_ field: Int, _ f: Float) {
    if f == 0 { return }
    varintValue(UInt64(field) << 3 | 5)
    bytes += (0..<4).map { UInt8((f.bitPattern >> (8 * UInt32($0))) & 0xFF) }
  }

  public mutating func double(_ field: Int, _ d: Double) {
    varintValue(UInt64(field) << 3 | 1)
    bytes += (0..<8).map { UInt8((d.bitPattern >> (8 * UInt64($0))) & 0xFF) }
  }

  /// A length-prefixed record (what the note and index files are made of).
  public static func delimited(_ records: [[UInt8]]) -> [UInt8] {
    var w = ProtoWriter()
    for r in records {
      w.varintValue(UInt64(r.count))
      w.bytes += r
    }
    return w.bytes
  }
}
