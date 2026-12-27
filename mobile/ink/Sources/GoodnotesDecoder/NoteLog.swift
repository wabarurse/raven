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
  /// Where the item's records start in the note file, and the records themselves (a descriptor and the item), kept so the item can be preserved if it is left out.
  public let recordIndex: Int
  public let records: [[UInt8]]

  public var color: GNColor? {
    guard let m = try? message.message(4) else { return nil }
    // Protobuf leaves a zero out: pure black is `{ 4: 1.0 }`. A colour message that is there reads each missing component as 0.
    return GNColor(m.float(1) ?? 0, m.float(2) ?? 0, m.float(3) ?? 0, m.float(4) ?? 0)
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

/// A picture on a page: its own kind of record (a descriptor, then a record holding the picture message in field 1). Read by `PictureDecoder`.
public struct RawPicture {
  public let id: String
  public let descriptor: ProtoMessage
  public let message: ProtoMessage
  public let isDeleted: Bool
  public let recordIndex: Int
  public let records: [[UInt8]]
}

/// A text box on a page: a descriptor, then a record holding the box in field 8 (frames like a picture's, a colour, a font size and the text as RTF in field 6). Ravenink has no
/// text boxes, so the reader reports it, with its words, and leaves it out.
public struct RawTextBox {
  public let id: String
  public let message: ProtoMessage
  public let isDeleted: Bool
  public let recordIndex: Int
  public let records: [[UInt8]]
}

/// A note file (`notes/<id>`): a sequence of length-prefixed protobuf records in pairs, a descriptor (the item's id, its replica clock, a deleted flag in field 3)
/// then the item (field 7: id, payload, class, colour, z place, deleted flag in field 14). The order is the file's, not the page's: use `RawItem.z`.
///
/// A record that is not part of that pattern is never an error of the file: it comes back as an `UnknownRecord` with its bytes (a pair whose second record has no
/// field 7 or another id, a record that is not a descriptor, a record left over at the end, a record that is not a protobuf message), and reading goes on after it.
public enum NoteLog {
  public struct Contents {
    public var items: [RawItem] = []
    /// Picture records (the second record of the pair holds the picture in field 1, not 7).
    public var pictures: [RawPicture] = []
    /// Text box records (the second record of the pair holds the text box in field 8).
    public var textBoxes: [RawTextBox] = []
    public var unknown: [(index: Int, record: UnknownRecord)] = []
  }

  /// `place` is filled in by the caller (it knows the page); the records are numbered from 0 in the file.
  public static func read(_ data: [UInt8], noteID: String, pageNumber: Int) -> Contents {
    func unknown(_ index: Int, id: String?, label: String, reason: String, _ records: [[UInt8]]) -> (Int, UnknownRecord) {
      (index, UnknownRecord(place: .page(number: pageNumber, noteID: noteID, recordIndex: index), id: id, label: label, reason: reason, records: records))
    }
    var out = Contents()
    let records: [[UInt8]]
    do { records = try ProtoMessage.delimited(data) } catch {
      out.unknown.append(unknown(0, id: nil, label: "note file", reason: "the file is not length-prefixed records (\(error)); nothing of it was read", [data]))
      return out
    }
    var k = 0
    while k < records.count {
      guard let descriptor = try? ProtoMessage(records[k]) else {
        out.unknown.append(unknown(k, id: nil, label: "record that is not a protobuf message", reason: "it does not parse", [records[k]]))
        k += 1
        continue
      }
      // A descriptor is a record with the item's id in field 1. Its other fields vary: a picture that was edited carries more (4 its file, 6, 7 and 11 more ids, 12 and 13 pairs of
      // ids), and field 7 there is an id, not the item message that only a pair's second record has. What is not a descriptor: a record that is only field 7 (an item) or only field 8
      // (a text box), or only field 1 holding a message (a picture), met where a descriptor was expected.
      guard let id = descriptor.string(1), !Self.isSecondRecord(descriptor) else {
        out.unknown.append(unknown(k, id: nil, label: "record that is not an item descriptor", reason: "fields \(descriptor.numbers)", [records[k]]))
        k += 1
        continue
      }
      guard k + 1 < records.count else {
        out.unknown.append(unknown(k, id: id, label: "descriptor without its item", reason: "the file ends after it", [records[k]]))
        break
      }
      let pair = [records[k], records[k + 1]]
      let second = try? ProtoMessage(records[k + 1])
      guard let second, let message = (try? second.message(7)) ?? nil else {
        // The second record of the pair is not an item (record 99 of an owner's file): another kind of object, kept whole.
        let numbers = second?.numbers.map(String.init).joined(separator: ",") ?? "not a message"
        let deleted = descriptor.varint(3) == 1
        if let second, second.numbers == [1], let picture = (try? second.message(1)) ?? nil, picture.string(1) == id {
          out.pictures.append(RawPicture(id: id, descriptor: descriptor, message: picture, isDeleted: deleted, recordIndex: k, records: pair))
        } else if let second, second.numbers == [8], let box = (try? second.message(8)) ?? nil, box.string(1) == id {
          out.textBoxes.append(RawTextBox(id: id, message: box, isDeleted: deleted, recordIndex: k, records: pair))
        } else if deleted {
          out.items.append(RawItem(id: id, kind: nil, isDeleted: true, message: (try? ProtoMessage([])) ?? descriptor, payload: nil, recordIndex: k, records: pair))
        } else {
          out.unknown.append(unknown(k + 1, id: id, label: second == nil ? "note record that is not a message" : "note record with field \(numbers)", reason: "the item record has no field 7 (the item message)", pair))
        }
        k += 2
        continue
      }
      guard message.string(1) == id else {
        out.unknown.append(unknown(k, id: id, label: "item with another id", reason: "descriptor and item name different ids", pair))
        k += 2
        continue
      }
      let deleted = descriptor.varint(3) == 1 || message.varint(14) == 1
      out.items.append(RawItem(id: id, kind: message.varint(3).map { Int($0) }, isDeleted: deleted, message: message, payload: message.bytes(2), recordIndex: k, records: pair))
      k += 2
    }
    return out
  }

  static func isSecondRecord(_ record: ProtoMessage) -> Bool {
    switch record.numbers {
    case [7], [8]: return true
    case [1]: return ((try? record.message(1)) ?? nil) != nil
    default: return false
    }
  }
}
