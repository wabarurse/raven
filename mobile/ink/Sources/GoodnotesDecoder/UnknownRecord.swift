import Foundation

/// A record the decoder does not understand and left out of the notebook, with its bytes, so nothing is lost: it is reported to the owner, kept in a sidecar
/// beside the converted output (never uploaded), and can be decoded later.
public struct UnknownRecord: Equatable {
  public enum Place: Equatable {
    /// In the document's object log (`index.events.pb`).
    case document
    /// In a page's note file: the page's 1-based number in reading order, and the record's index in the file.
    case page(number: Int, noteID: String, recordIndex: Int)
  }

  public var place: Place
  /// The item's or object's id, when it has one.
  public var id: String?
  /// What kind of record it is, for grouping in a report: "item class 7", "note record with field 8", "event kind 77", ...
  public var label: String
  /// Why it was left out.
  public var reason: String
  /// The raw records it was read from (a descriptor and its item, or one record).
  public var records: [[UInt8]]

  public init(place: Place, id: String?, label: String, reason: String, records: [[UInt8]]) {
    self.place = place
    self.id = id
    self.label = label
    self.reason = reason
    self.records = records
  }

  /// "record 99 of note A76CD312-...: item class 7 (reason)" for a one-line report.
  public var summary: String {
    let id = self.id.map { " \($0)" } ?? ""
    switch place {
    case .document: return "\(label)\(id): \(reason)"
    case .page(_, _, let index): return "record \(index)\(id): \(label): \(reason)"
    }
  }

  public var byteCount: Int { records.reduce(0) { $0 + $1.count } }
}

extension DecodeReport {
  /// Every record the notebook lost, document-level first, then by page. A page in the document's trash is not in the notebook, so what its records held is not lost
  /// from it (4,300 "strokes without a colour" of one owner's file were on trashed pages).
  public var allUnknown: [UnknownRecord] { unknownRecords + pages.flatMap { $0.unknown } }
}

/// The text form of a protobuf message, schema-less: field number, wire type and value, nested messages and strings opened where they parse. For the sidecar,
/// so an unknown record can be read without a tool.
public enum ProtoDump {
  public static func text(_ bytes: [UInt8], maxDepth: Int = 6) -> [String] {
    var out: [String] = []
    dump(bytes, indent: 0, maxDepth: maxDepth, into: &out)
    return out
  }

  private static func dump(_ bytes: [UInt8], indent: Int, maxDepth: Int, into out: inout [String]) {
    guard let message = try? ProtoMessage(bytes) else {
      out.append(String(repeating: "  ", count: indent) + "(not a message) " + hex(bytes, limit: 48))
      return
    }
    let pad = String(repeating: "  ", count: indent)
    for field in message.fields {
      switch field.value {
      case .varint(let v): out.append("\(pad)\(field.number) = \(v)")
      case .fixed32(let v): out.append("\(pad)\(field.number) f32 \(Float(bitPattern: v)) (0x\(String(v, radix: 16)))")
      case .fixed64(let v): out.append("\(pad)\(field.number) f64 \(Double(bitPattern: v)) (0x\(String(v, radix: 16)))")
      case .bytes(let b):
        if b.isEmpty {
          out.append("\(pad)\(field.number) empty")
        } else if b.count >= 2, b.allSatisfy({ $0 >= 32 && $0 < 127 }) {
          out.append("\(pad)\(field.number) str \"\(String(decoding: b, as: UTF8.self))\"")
        } else if b.starts(with: Array("bv4".utf8)), let raw = try? AppleLZ4.decode(b) {
          out.append("\(pad)\(field.number) lz4 -> \(raw.count) bytes: " + (raw.starts(with: Array("tpl".utf8)) ? tplHead(raw) : hex(raw, limit: 32)))
        } else if indent < maxDepth, (try? ProtoMessage(b)) != nil {
          out.append("\(pad)\(field.number) message (\(b.count) bytes)")
          dump(b, indent: indent + 1, maxDepth: maxDepth, into: &out)
        } else {
          out.append("\(pad)\(field.number) bytes (\(b.count)) \(hex(b, limit: 32))")
        }
      }
    }
  }

  private static func tplHead(_ raw: [UInt8]) -> String {
    (try? TplImage(raw)).map { "tpl \($0.format)" } ?? "tpl (does not parse)"
  }

  static func hex(_ b: [UInt8], limit: Int) -> String {
    b.prefix(limit).map { String(format: "%02x", $0) }.joined() + (b.count > limit ? "…" : "")
  }
}

/// Records left out, counted by page and kind: what the owner is told ("page 2: 3 x item class 7").
public struct LeftOutGroup: Equatable {
  /// The page's 1-based number; nil for the document's own records.
  public var page: Int?
  public var label: String
  public var count: Int
  public var bytes: Int

  public var text: String { "\(count) x \(label)" }
}

extension DecodeReport {
  /// The left-out records grouped by page and label, document first, then pages in order, labels in first-seen order.
  public var leftOutGroups: [LeftOutGroup] {
    var groups: [LeftOutGroup] = []
    for record in allUnknown {
      var page: Int?
      if case .page(let number, _, _) = record.place { page = number }
      if let i = groups.firstIndex(where: { $0.page == page && $0.label == record.label }) {
        groups[i].count += 1
        groups[i].bytes += record.byteCount
      } else {
        groups.append(LeftOutGroup(page: page, label: record.label, count: 1, bytes: record.byteCount))
      }
    }
    return groups.sorted { ($0.page ?? 0) < ($1.page ?? 0) }
  }

  /// The same as plain sentences: "page 2: 3 records left out (3 x note record with field 8)".
  public var leftOutSentences: [String] {
    var lines: [String] = []
    let groups = leftOutGroups
    for page in Set(groups.map { $0.page }).sorted(by: { ($0 ?? 0) < ($1 ?? 0) }) {
      let mine = groups.filter { $0.page == page }
      let total = mine.reduce(0) { $0 + $1.count }
      let what = mine.map { $0.text }.joined(separator: ", ")
      lines.append((page.map { "page \($0)" } ?? "document") + ": \(total) record\(total == 1 ? "" : "s") left out (\(what))")
    }
    lines += pageProblems
    return lines
  }
}
