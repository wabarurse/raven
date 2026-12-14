import Foundation

/// `index.events.pb`: the document's object log. Each record is `{1: object id, K: object}`, K saying what the object is. This file's kinds (K) and what the
/// decoder does with each; a kind not listed is an unparsed record type.
public enum EventKind: Int, CaseIterable {
  /// A page's paper: its size (field 8: width, height), the attachment (a PDF) it is drawn on (field 4).
  case paper = 2
  /// An attachment (a file in `attachments/`).
  case attachment = 6
  /// Where the document was last left (the page being viewed). Not content.
  case viewState = 10
  /// The document's properties (locale, language). Not content.
  case properties = 30
  /// The document's title (field 2, field 1).
  case title = 31
  /// A page: its paper (field 3), its place in the order (field 4, a fractional-index string compared as text), its background colours (field 17).
  case page = 54
  /// A page's removal marker (the page is in the document's trash).
  case pageRemoval = 56
  /// A note: the container of a page's items (file `notes/<id>`).
  case note = 102
  /// An attachment's link to the document.
  case attachmentLink = 103
  /// A recognised-text unit of a note's handwriting (the search index source). Derived data.
  case searchUnit = 104
  /// A recognised-word entry of a note. Derived data.
  case searchWord = 105

  /// Why a kind is not converted, nil for the kinds that are read.
  public var skipReason: String? {
    switch self {
    case .viewState: return "reading position (not content)"
    case .properties: return "document properties (locale)"
    case .attachmentLink: return "attachment bookkeeping"
    case .searchUnit, .searchWord: return "handwriting-recognition search index (derived from the ink)"
    default: return nil
    }
  }
}

public struct EventRecord {
  public let id: String
  public let kind: Int
  public let message: ProtoMessage
  /// The record's bytes, kept in case it is left out.
  public let raw: [UInt8]
}

public enum EventIndex {
  /// Every record of the object log: the ones that read, and the ones that do not hold exactly one object (left out with their bytes, never an error of the file).
  public static func read(_ data: [UInt8]) throws -> (records: [EventRecord], unknown: [UnknownRecord]) {
    var records: [EventRecord] = []
    var unknown: [UnknownRecord] = []
    for bytes in try ProtoMessage.delimited(data) {
      guard let record = try? ProtoMessage(bytes), let id = record.string(1) else {
        unknown.append(UnknownRecord(place: .document, id: nil, label: "event record without an id", reason: "it is not a message with an id in field 1", records: [bytes]))
        continue
      }
      let kinds = record.numbers.filter { $0 != 1 }
      guard kinds.count == 1, let kind = kinds.first, let message = (try? record.message(kind)) ?? nil else {
        unknown.append(UnknownRecord(place: .document, id: id, label: "event record with fields \(kinds)", reason: "it does not hold exactly one object", records: [bytes]))
        continue
      }
      records.append(EventRecord(id: id, kind: kind, message: message, raw: bytes))
    }
    return (records, unknown)
  }
}
