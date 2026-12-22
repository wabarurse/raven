import Foundation

/// What reading a file found, page by page, for the importer's report and for the tests.
public struct PageDecodeReport: Equatable {
  public var pageID: String
  public var noteID: String
  public var order: String
  public var strokes = 0
  public var strokeNodes = 0
  public var lines = 0
  /// Polylines, rectangles and circles (the shapes drawn with the pen that are not a straight line).
  public var shapes = 0
  public var images = 0
  /// Items that are in the file but erased (tombstones): not converted.
  public var tombstones = 0
  /// Live items with an empty path: not converted.
  public var emptyItems = 0
  /// One line per record left out (the same records as `unknown`, in words).
  public var unparsed: [String] = []
  /// The records left out of this page, with their bytes.
  public var unknown: [UnknownRecord] = []

  public init(pageID: String, noteID: String, order: String) {
    self.pageID = pageID
    self.noteID = noteID
    self.order = order
  }
}

extension PageDecodeReport {
  /// Leaves a record out of the page: counted, described and kept with its bytes.
  public mutating func leaveOut(_ record: UnknownRecord) {
    unknown.append(record)
    unparsed.append(record.summary)
  }
}

extension DecodeReport {
  /// Leaves a document-level record out.
  public mutating func leaveOut(_ record: UnknownRecord) {
    unknownRecords.append(record)
    unparsed.append(record.summary)
  }
}

public struct DecodeReport: Equatable {
  public var title = ""
  /// Live pages in reading order.
  public var pages: [PageDecodeReport] = []
  /// Pages the document has put in its trash (kept out of the notebook).
  public var removedPages: [PageDecodeReport] = []
  /// Event kinds that were read but not converted, with their reason and how many records.
  public var skippedKinds: [(kind: Int, reason: String, count: Int)] = []
  /// Document-level records the decoder does not understand, in words. They are left out of the notebook and reported.
  public var unparsed: [String] = []
  /// The document-level records left out, with their bytes (page records are in each page's report).
  public var unknownRecords: [UnknownRecord] = []
  /// Pages whose paper or note could not be read as the file describes them, imported with a stand-in (a blank page), with why.
  public var pageProblems: [String] = []
  public var attachmentsUsed = 0
  /// Other entries of the zip that the importer does not read (thumbnail, search previews), with why.
  public var ignoredEntries: [String] = []

  /// Nothing was left out (no record unknown, no page imported with a stand-in).
  public var isClean: Bool { unparsed.isEmpty && pageProblems.isEmpty && pages.allSatisfy { $0.unparsed.isEmpty } && removedPages.allSatisfy { $0.unparsed.isEmpty } }

  public init() {}

  public static func == (a: DecodeReport, b: DecodeReport) -> Bool {
    a.title == b.title && a.pages == b.pages && a.removedPages == b.removedPages && a.unparsed == b.unparsed && a.attachmentsUsed == b.attachmentsUsed
      && a.skippedKinds.map { "\($0.kind)|\($0.reason)|\($0.count)" } == b.skippedKinds.map { "\($0.kind)|\($0.reason)|\($0.count)" }
  }
}
