import Foundation

/// One record of a note file before its payload is read: the item's identity and the fields the decoders key on.
public struct RawItem {
  public let id: String
  /// The item's class number (item field 3): 1 for a variable-width stroke; absent for the straight-line shape.
  public let kind: Int?
  public let isDeleted: Bool
  /// The item's own message (the pair's second record, field 7), for a decoder that needs a field not named here.
  public let message: ProtoMessage
  let payload: [UInt8]?

  public var color: GNColor? {
    guard let m = try? message.message(4) else { return nil }
    guard let r = m.float(1), let g = m.float(2), let b = m.float(3), let a = m.float(4) else { return nil }
    return GNColor(r, g, b, a)
  }

  /// Where the item has been moved to (item field 6: x = field 1, y = field 2, page units; a number left out is 0). Moving a selection in Goodnotes stores this
  /// offset instead of rewriting the points: the item is drawn at its stored points plus this. Zero for an item never moved.
  public var offset: GNPoint {
    guard let m = try? message.message(6) else { return GNPoint(0, 0) }
    return GNPoint(Double(m.float(1) ?? 0), Double(m.float(2) ?? 0))
  }

  /// Throws when item field 6 holds more than the x, y offset (a turn or a resize from the lasso would be lost if it were ignored).
  public func checkOffsetIsAMoveOnly() throws {
    guard let m = try message.message(6) else { return }
    let other = m.numbers.filter { $0 != 1 && $0 != 2 }
    if !other.isEmpty { throw ItemFailure("item field 6 holds fields \(other) beside the move offset (a turn or resize?)") }
  }

  /// The item's place in the page's z-order (item field 7, its first field's first field): unique per item of a page. The bottom item's place is 0, which the
  /// format leaves out (a protobuf default), so a missing number is 0.
  public var z: Int {
    guard let place = try? message.message(7), let inner = try? place.message(1) else { return 0 }
    return inner.varint(1).map { Int($0) } ?? 0
  }

  /// The second number of the item's z place (item field 7 > 1 > 2), which tells apart items that share the first.
  public var zTiebreak: UInt64 {
    guard let place = try? message.message(7), let inner = try? place.message(1) else { return 0 }
    return inner.varint(2) ?? 0
  }

  /// The decompressed tpl image of the payload; throws when the payload is missing or is not a tpl image.
  public func image() throws -> TplImage {
    guard let payload, !payload.isEmpty else { throw ProtoFailure.missingField(2) }
    return try TplImage(try AppleLZ4.decode(payload))
  }
}

/// A note file (`notes/<id>`): a sequence of length-prefixed protobuf records in pairs, a descriptor (the item's id, its replica clock, a deleted flag in field 3)
/// then the item (field 7: id, payload, class, colour, z place, deleted flag in field 14). The order is the file's, not the page's: use `RawItem.z`.
public enum NoteLog {
  public enum Failure: Error, Equatable, CustomStringConvertible {
    case oddRecordCount(Int)
    case notADescriptor(index: Int)
    case notAnItem(index: Int)
    case idMismatch(index: Int)

    public var description: String {
      switch self {
      case .oddRecordCount(let n): return "note file holds \(n) records, not an even number"
      case .notADescriptor(let i): return "record \(i) is not an item descriptor"
      case .notAnItem(let i): return "record \(i) is not an item"
      case .idMismatch(let i): return "descriptor and item at record \(i) name different ids"
      }
    }
  }

  public static func items(in data: [UInt8]) throws -> [RawItem] {
    let records = try ProtoMessage.delimited(data)
    guard records.count % 2 == 0 else { throw Failure.oddRecordCount(records.count) }
    var out: [RawItem] = []
    out.reserveCapacity(records.count / 2)
    for k in stride(from: 0, to: records.count, by: 2) {
      let descriptor = try ProtoMessage(records[k])
      guard let id = descriptor.string(1), !descriptor.has(7) else { throw Failure.notADescriptor(index: k) }
      let wrapper = try ProtoMessage(records[k + 1])
      guard let message = try wrapper.message(7) else { throw Failure.notAnItem(index: k + 1) }
      guard message.string(1) == id else { throw Failure.idMismatch(index: k) }
      let deleted = descriptor.varint(3) == 1 || message.varint(14) == 1
      out.append(RawItem(id: id, kind: message.varint(3).map { Int($0) }, isDeleted: deleted, message: message, payload: message.bytes(2)))
    }
    return out
  }
}
