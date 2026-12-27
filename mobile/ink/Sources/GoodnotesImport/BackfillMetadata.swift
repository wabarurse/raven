import Foundation

/// What the backfill script (scripts/goodnotes-backfill) needs to know about a converted package that the package does not say: the notebook's id (derived from the
/// Goodnotes document id: the same for every import), its title, page count, cover tone and the document's own times. Written beside the package as
/// `<name>.backfill.json` (the package itself stays what the app writes). The script reads the package's files for everything else (hashes, assets).
public struct BackfillMetadata: Codable, Equatable {
  public static let currentVersion = 2
  /// Used for a document without times in its log: any fixed date keeps the import repeatable.
  public static let fallbackDate = Date(timeIntervalSince1970: 1_577_836_800)

  public var version = BackfillMetadata.currentVersion
  /// The `.goodnotes` file's name (for the report only).
  public var source: String
  public var goodnotesDocumentId: String?
  public var notebookId: String
  public var title: String
  /// The package's directory name, next to this file.
  public var package: String
  public var pageCount: Int
  public var coverTone: String
  public var createdAt: String
  public var editedAt: String
  public var stats: Stats

  /// What the notebook holds, for the backfill's report.
  public struct Stats: Codable, Equatable {
    public var strokes: Int
    public var pictures: Int
    public var pdfPages: Int
    public var pdfFiles: Int
    /// Records of the Goodnotes file the converter could not read and left out of the notebook (their bytes are in `<name>.unknown-records.json`).
    public var leftOut: Int
  }

  public init(source: String, goodnotesDocumentId: String?, notebook: ConvertedNotebook, package: String, leftOut: Int) {
    self.source = source
    self.goodnotesDocumentId = goodnotesDocumentId
    notebookId = notebook.id.uuidString.lowercased()
    title = notebook.title
    self.package = package
    pageCount = notebook.pages.count
    coverTone = notebook.coverTone
    let formatter = ISO8601DateFormatter()
    createdAt = formatter.string(from: notebook.createdAt ?? Self.fallbackDate)
    editedAt = formatter.string(from: notebook.modifiedAt ?? notebook.createdAt ?? Self.fallbackDate)
    let pdfLabels = notebook.pageReports.map(\.background).filter { $0.hasPrefix("PDF ") }
    stats = Stats(
      strokes: notebook.pageReports.reduce(0) { $0 + $1.strokes }, pictures: notebook.pageReports.reduce(0) { $0 + $1.images },
      pdfPages: pdfLabels.count, pdfFiles: Set(pdfLabels.map { $0.split(separator: "#").first.map(String.init) ?? $0 }).count, leftOut: leftOut)
  }

  public static func fileName(forPackage package: String) -> String { (package as NSString).deletingPathExtension + ".backfill.json" }

  public func write(to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(self).write(to: url, options: .atomic)
  }
}
