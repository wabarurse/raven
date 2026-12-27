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
  /// A page's new place in the page list (field 3, field 1: a fractional-index string like the page's own field 4), written when the person moves the page.
  /// The last one in the log wins over the page's own place.
  case pageOrder = 55
  /// A note: the container of a page's items (file `notes/<id>`).
  case note = 102
  /// An attachment's link to the document.
  case attachmentLink = 103
  /// A recognised-text unit of a note's handwriting (the search index source). Derived data.
  case searchUnit = 104
  /// Records that appear in the owner's files and hold nothing that is drawn. None names a page (54), a note (102), a paper (2) or an attachment (6): measured over every record
  /// of these kinds in 412 notebooks, the only ids inside are their own, other records of these kinds, and kind 10's; there is no page geometry in them either.
  /// An outline entry: a title the person (or the PDF's own outline) gave, and where it points. Navigation: ravenink has no outline.
  case outline = 62
  case pdfOutline = 65
  /// A view state with a scroll position.
  case viewLayout = 33
  /// Registers and indexes of ids and replica clocks that Goodnotes keeps for syncing and ordering (fractional-index sort keys, element ids).
  case register34 = 34
  case register57 = 57
  case register59 = 59
  case elementIndex = 106
  /// A sharing / collaboration record (the owner's name, the document's title, ids).
  case sharing = 140
  /// A recognised-word entry of a note. Derived data.
  case searchWord = 105

  /// Whether the record's time (field 10) counts as an edit of the document (its created / modified dates). The view state never did; the kinds added to the known
  /// set for the report (outlines, registers, indexes) did not either, because the dates of a notebook must not depend on what a report can name.
  public var countsAsEdit: Bool {
    switch self {
    case .viewState, .outline, .pdfOutline, .viewLayout, .pageOrder, .register34, .register57, .register59, .elementIndex, .sharing: return false
    default: return true
    }
  }

  /// Why a kind is not converted, nil for the kinds that are read.
  public var skipReason: String? {
    switch self {
    case .viewState: return "reading position (not content)"
    case .properties: return "document properties (locale)"
    case .attachmentLink: return "attachment bookkeeping"
    case .searchUnit, .searchWord: return "handwriting-recognition search index (derived from the ink)"
    case .outline: return "outline entry (a title and where it points: navigation, nothing is drawn; ravenink has no outline)"
    case .pdfOutline: return "outline entry from the PDF (\"Slide 76\" and where it points: navigation, nothing is drawn)"
    case .viewLayout: return "view state (a scroll position and ids: nothing is drawn)"
    case .register34, .register57, .register59: return "ids and replica clocks only (ordering / sync bookkeeping: nothing is drawn)"
    case .elementIndex: return "index of element ids and replica clocks (sync bookkeeping: nothing is drawn)"
    case .sharing: return "sharing record (names, ids and clocks: nothing is drawn)"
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
