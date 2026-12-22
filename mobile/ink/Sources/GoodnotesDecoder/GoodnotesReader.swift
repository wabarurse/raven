import Foundation

/// Reads a `.goodnotes` file (a zip) into a `GNDocument` and a `DecodeReport`. Never writes anything; reads only the file it is given.
///
/// How the file is laid out (from the owner's own file; Goodnotes publishes no spec):
///   index.events.pb    the object log (`EventIndex`): pages, their paper, their order, attachments, the title
///   notes/<id>         one note per page: the page's items (`NoteLog`). The note of a page is named by the page's id with its last byte one higher.
///   attachments/<id>   a file (a PDF) the paper of a page is drawn on
///   thumbnail.jpg, search/<id>, index.notes/attachments/search.pb, document.info.pb, schema.pb   not content: listed in the report as ignored
public struct GoodnotesReader {
  public enum Failure: Error, Equatable, CustomStringConvertible {
    case notAGoodnotesFile(String)
    case noPages
    case missingNote(page: String, expected: String)
    case missingPaper(page: String, paper: String)
    case missingAttachment(String)

    public var description: String {
      switch self {
      case .notAGoodnotesFile(let why): return "not a Goodnotes file (\(why))"
      case .noPages: return "the file has no pages"
      case .missingNote(let page, let expected): return "page \(page) has no note file \(expected)"
      case .missingPaper(let page, let paper): return "page \(page) names paper \(paper), which the file does not define"
      case .missingAttachment(let id): return "attachment \(id) is not in the file"
      }
    }
  }

  public let decoders: ItemDecoderRegistry
  /// Pages the document keeps in its trash are left out of `pages` (listed in the report) unless this is set.
  public let keepRemovedPages: Bool

  public init(decoders: ItemDecoderRegistry = .standard, keepRemovedPages: Bool = false) {
    self.decoders = decoders
    self.keepRemovedPages = keepRemovedPages
  }

  public func read(contentsOf url: URL) throws -> (document: GNDocument, report: DecodeReport) {
    try read(ZipArchive(contentsOf: url))
  }

  /// `index.attachments.pb`: records `{1: attachment id, 2: "attachments/<file name>"}`. A file that is missing or unreadable gives no entries (the paper's id is then tried as a file name).
  static func attachmentFiles(_ zip: ZipArchive) -> [String: String] {
    guard zip.contains("index.attachments.pb"), let data = try? zip.data(for: "index.attachments.pb"), let records = try? ProtoMessage.delimited([UInt8](data)) else { return [:] }
    var files: [String: String] = [:]
    for bytes in records {
      if let record = try? ProtoMessage(bytes), let id = record.string(1), let path = record.string(2) { files[id] = path }
    }
    return files
  }

  public func read(_ zip: ZipArchive) throws -> (document: GNDocument, report: DecodeReport) {
    guard zip.contains("index.events.pb") else { throw Failure.notAGoodnotesFile("no index.events.pb") }
    var report = DecodeReport()
    let (records, malformed) = try EventIndex.read([UInt8](try zip.data(for: "index.events.pb")))
    for u in malformed { report.leaveOut(u) }

    var papers: [String: (size: GNPoint, attachment: String?, pdfPage: Int)] = [:]
    // A document made from an imported PDF names the paper's file through `index.attachments.pb` (attachment id -> `attachments/<file>`); the older papers' ids are the file names.
    let attachmentFiles = Self.attachmentFiles(zip)
    var pageRefs: [(id: String, paper: String, order: String, color: GNColor?)] = []
    var pageIDs: Set<String> = []
    // The trash flag of each page: a register (field 3, value in its field 1: 1 = in the trash, left out = 0 = restored). The last record in the log wins.
    var removed: [String: Bool] = [:]
    // A page moved in the page list: its new place (a kind 55 record); the last one in the log wins over the place the page was made at.
    var movedTo: [String: String] = [:]
    var attachmentIDs: [String] = []
    var title = "Untitled"
    var documentID: UUID?
    var editTimes: [Double] = []
    var skipped: [Int: Int] = [:]
    for record in records {
      guard let kind = EventKind(rawValue: record.kind) else {
        report.leaveOut(UnknownRecord(place: .document, id: record.id, label: "event kind \(record.kind)", reason: "no decoder for this kind of object", records: [record.raw]))
        continue
      }
      let m = record.message
      if kind.countsAsEdit, let ms = m.double(10), ms.isFinite, ms > 0 { editTimes.append(ms) }
      switch kind {
      case .paper:
        guard let size = try m.message(8), let w = size.float(1), let h = size.float(2), w > 0, h > 0 else {
          report.leaveOut(UnknownRecord(place: .document, id: record.id, label: "paper without a size", reason: "no width and height in field 8", records: [record.raw]))
          continue
        }
        // Field 5 is the 1-based page of the attachment's PDF the paper is (1 in every paper of the template-paper files, 1..N in a document made from a PDF: the owner's math117
        // exams count up page by page). Field 6 is 1 in every file seen; any other value is unparsed rather than guessed.
        if m.string(4) != nil, (m.varint(6) ?? 1) != 1 {
          report.leaveOut(UnknownRecord(place: .document, id: record.id, label: "paper on a PDF, field 6 = \(m.varint(6) ?? 1)", reason: "what it says is unknown: ignored", records: [record.raw]))
        }
        papers[record.id] = (GNPoint(Double(w), Double(h)), m.string(4), Int(max(1, min(m.varint(5) ?? 1, 100_000)) - 1))
      case .attachment:
        attachmentIDs.append(record.id)
      case .title:
        if let name = try m.message(2)?.string(1) { title = name }
        documentID = UUID(uuidString: record.id)
      case .page:
        guard let paper = try m.message(3)?.string(1), let order = try m.message(4)?.string(1) else {
          report.leaveOut(UnknownRecord(place: .document, id: record.id, label: "page without its paper or order", reason: "the page cannot be placed: left out", records: [record.raw]))
          continue
        }
        // A page id seen twice would be a later version of the page (an edit in the log) that this decoder cannot merge: unparsed, never two pages.
        guard pageIDs.insert(record.id).inserted else {
          report.leaveOut(UnknownRecord(place: .document, id: record.id, label: "second record of a page", reason: "a later version of the page that cannot be merged: the first is used", records: [record.raw]))
          continue
        }
        pageRefs.append((record.id, paper, order, Self.pageColor(m)))
      case .pageRemoval:
        removed[record.id] = try m.message(3)?.varint(1) == 1
      case .pageOrder:
        if let order = try m.message(3)?.string(1), !order.isEmpty { movedTo[record.id] = order }
      case .note:
        break
      default:
        skipped[record.kind, default: 0] += 1
      }
    }
    report.skippedKinds = skipped.keys.sorted().map { ($0, EventKind(rawValue: $0)?.skipReason ?? "", skipped[$0] ?? 0) }
    report.title = title

    // Reading order: the fractional-index strings compared as text (their alphabet is in ASCII order), ties by id.
    pageRefs = pageRefs.map { ref in (ref.id, ref.paper, movedTo[ref.id] ?? ref.order, ref.color) }
    pageRefs.sort { ($0.order, $0.id) < ($1.order, $1.id) }
    var pages: [GNPage] = []
    var usedAttachments: Set<String> = []
    var attachmentPaths: [String: String] = [:]
    for (number, ref) in pageRefs.enumerated() {
      let candidates = [Self.noteID(forPage: ref.id), Self.noteIDCarrying(forPage: ref.id)].compactMap { $0 }
      let noteID = candidates.first(where: { zip.contains("notes/\($0)") })
      var pageReport = PageDecodeReport(pageID: ref.id, noteID: noteID ?? candidates[0], order: ref.order)
      var items: [GNItem] = []
      if let noteID {
        items = try readItems(try zip.data(for: "notes/\(noteID)"), into: &pageReport, pageNumber: number + 1, attachment: { id in
          let path = attachmentFiles[id] ?? "attachments/\(id)"
          return zip.contains(path) ? try? zip.data(for: path) : nil
        })
      } else {
        report.pageProblems.append("page \(number + 1) (\(ref.id)) has no note file notes/\(candidates[0]): imported empty")
      }
      var size = GNPoint(612, 792)
      if let paper = papers[ref.paper] { size = paper.size } else {
        report.pageProblems.append("page \(number + 1) names paper \(ref.paper), which the file does not define: imported as Letter")
      }
      var background: GNBackground = .plain(ref.color ?? GNColor(1, 1, 1))
      if let paper = papers[ref.paper], let attachment = paper.attachment {
        let file = attachmentFiles[attachment] ?? (attachmentIDs.contains(attachment) ? "attachments/\(attachment)" : nil)
        if let file, zip.contains(file) {
          usedAttachments.insert(attachment)
          attachmentPaths[attachment] = file
          background = .pdf(attachment: UUID(uuidString: attachment) ?? UUID(), pageIndex: paper.pdfPage)
        } else {
          report.pageProblems.append("page \(number + 1): its paper's attachment \(attachment) is not in the file: imported on plain paper")
        }
      }
      if removed[ref.id] == true, !keepRemovedPages {
        report.removedPages.append(pageReport)
      } else {
        report.pages.append(pageReport)
        pages.append(GNPage(id: UUID(uuidString: ref.id) ?? UUID(), size: size, background: background, items: items))
      }
    }
    guard !pages.isEmpty else { throw Failure.noPages }

    var attachments: [UUID: GNAttachment] = [:]
    for id in usedAttachments.sorted() {
      guard let uuid = UUID(uuidString: id) else { continue }
      attachments[uuid] = GNAttachment(id: uuid, data: try zip.data(for: attachmentPaths[id] ?? "attachments/\(id)"))
    }
    report.attachmentsUsed = attachments.count
    let read: Set<String> = ["index.events.pb", "index.attachments.pb"]
    report.ignoredEntries = zip.entries.filter { !$0.isDirectory && !read.contains($0.name) && !$0.name.hasPrefix("notes/") && !$0.name.hasPrefix("attachments/") }.map { $0.name }
    let date = { (ms: Double) in Date(timeIntervalSince1970: ms / 1000) }
    return (GNDocument(title: title, pages: pages, attachments: attachments, id: documentID, createdAt: editTimes.min().map(date), modifiedAt: editTimes.max().map(date)), report)
  }

  /// A page's note: the page's id with its last byte one higher (every page of the owner's file follows this).
  static func noteID(forPage id: String) -> String {
    guard id.count >= 2, let last = UInt8(id.suffix(2), radix: 16) else { return id }
    return String(id.dropLast(2)) + String(format: "%02X", last &+ 1)
  }

  /// The same, with the id read as one 128-bit number (a last byte of FF carries into the byte before it); tried when the first name is not in the file.
  static func noteIDCarrying(forPage id: String) -> String? {
    let hex = id.replacingOccurrences(of: "-", with: "")
    guard hex.count == 32, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
    var digits = Array(hex.uppercased())
    var i = digits.count - 1
    while i >= 0 {
      let v = Int(String(digits[i]), radix: 16)! + 1
      digits[i] = Character(String(format: "%X", v % 16))
      if v < 16 { break }
      i -= 1
    }
    let s = String(digits)
    let parts = [s.prefix(8), s.dropFirst(8).prefix(4), s.dropFirst(12).prefix(4), s.dropFirst(16).prefix(4), s.dropFirst(20)]
    return parts.map(String.init).joined(separator: "-")
  }

  /// A page's own paper colour (page field 17: a register holding a pair of colours, the first for the light look), used when the page has no PDF paper.
  static func pageColor(_ page: ProtoMessage) -> GNColor? {
    guard let pair = try? page.message(17)?.message(1)?.message(2), let c = try? pair.message(1) else { return nil }
    return GNColor(c.float(1) ?? 0, c.float(2) ?? 0, c.float(3) ?? 0, c.float(4) ?? 0)
  }

  func readItems(_ data: Data, into report: inout PageDecodeReport, pageNumber: Int, attachment: (String) -> Data?) throws -> [GNItem] {
    var items: [(z: Int, tie: UInt64, item: GNItem)] = []
    let contents = NoteLog.read([UInt8](data), noteID: report.noteID, pageNumber: pageNumber)
    for entry in contents.unknown { report.leaveOut(entry.record) }
    func leaveOut(_ raw: RawItem, label: String, reason: String) {
      report.leaveOut(UnknownRecord(place: .page(number: pageNumber, noteID: report.noteID, recordIndex: raw.recordIndex + 1), id: raw.id, label: label, reason: reason, records: raw.records))
    }
    for raw in contents.pictures {
      if raw.isDeleted {
        report.tombstones += 1
        continue
      }
      do {
        let picture = try PictureDecoder().decode(raw, attachment: attachment)
        report.images += 1
        items.append((picture.z, picture.tie, GNItem(id: UUID(uuidString: raw.id) ?? UUID(), z: picture.z, content: .image(picture.image))))
      } catch {
        report.leaveOut(UnknownRecord(place: .page(number: pageNumber, noteID: report.noteID, recordIndex: raw.recordIndex + 1), id: raw.id, label: "picture", reason: "\(error)", records: raw.records))
      }
    }
    for raw in contents.textBoxes {
      if raw.isDeleted {
        report.tombstones += 1
        continue
      }
      let words = RTFText.plain(raw.message.bytes(6) ?? [])
      report.leaveOut(UnknownRecord(place: .page(number: pageNumber, noteID: report.noteID, recordIndex: raw.recordIndex + 1), id: raw.id, label: "text box",
                                    reason: "ravenink has no text boxes; the words are in the report: \(words.isEmpty ? "(none)" : "\"\(words)\"")", records: raw.records))
    }
    for raw in contents.items {
      if raw.isDeleted {
        report.tombstones += 1
        continue
      }
      do {
        try raw.checkOffsetIsAMoveOnly()
        let image = try raw.image()
        guard let decoder = decoders.decoder(for: raw, format: image.format) else {
          leaveOut(raw, label: "item class \(raw.kind.map(String.init) ?? "none")", reason: "no decoder for format \(image.format)")
          continue
        }
        let contents = try decoder.decode(raw, image: image)
        if contents.isEmpty {
          report.emptyItems += 1
          continue
        }
        let z = raw.z
        let tie = raw.zTiebreak
        for content in contents {
          switch content {
          case .stroke(let s):
            report.strokes += 1
            report.strokeNodes += 1 + 2 * s.segments.count
          case .line: report.lines += 1
          case .polyline, .ellipse: report.shapes += 1
          case .image: report.images += 1
          }
          items.append((z, tie, GNItem(id: UUID(uuidString: raw.id) ?? UUID(), z: z, content: content)))
        }
      } catch {
        leaveOut(raw, label: "item class \(raw.kind.map(String.init) ?? "none")", reason: "\(error)")
      }
    }
    // Items can share a place (the owner's page 2 has 24 pasted together); the place's second number orders them, so the order never depends on the file's.
    return items.enumerated().sorted { ($0.element.z, $0.element.tie, $0.offset) < ($1.element.z, $1.element.tie, $1.offset) }.map { $0.element.item }
  }
}
