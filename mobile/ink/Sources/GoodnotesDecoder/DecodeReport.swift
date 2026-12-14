import Foundation

/// What reading a file found, page by page, for the importer's report and for the tests.
public struct PageDecodeReport: Equatable {
  public var pageID: String
  public var noteID: String
  public var order: String
  public var strokes = 0
  public var strokeNodes = 0
  public var lines = 0
  public var images = 0
  /// Items that are in the file but erased (tombstones): not converted.
  public var tombstones = 0
  /// Live items with an empty path: not converted.
  public var emptyItems = 0
  public var unparsed: [String] = []

  public init(pageID: String, noteID: String, order: String) {
    self.pageID = pageID
    self.noteID = noteID
    self.order = order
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
  /// Record types and items the decoder does not understand. A non-empty list is a failed import.
  public var unparsed: [String] = []
  public var attachmentsUsed = 0
  /// Other entries of the zip that the importer does not read (thumbnail, search previews), with why.
  public var ignoredEntries: [String] = []

  public var isClean: Bool { unparsed.isEmpty && pages.allSatisfy { $0.unparsed.isEmpty } }

  public init() {}

  public static func == (a: DecodeReport, b: DecodeReport) -> Bool {
    a.title == b.title && a.pages == b.pages && a.removedPages == b.removedPages && a.unparsed == b.unparsed && a.attachmentsUsed == b.attachmentsUsed
      && a.skippedKinds.map { "\($0.kind)|\($0.reason)|\($0.count)" } == b.skippedKinds.map { "\($0.kind)|\($0.reason)|\($0.count)" }
  }
}
