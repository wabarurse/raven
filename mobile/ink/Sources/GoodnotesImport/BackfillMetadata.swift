import Foundation

/// What the server backfill (backend/cmd/inkbackfill) needs to know about a converted package that the package does not say: the notebook's id (derived from the
/// Goodnotes document id: the same for every import), its title, page count, cover tone and the document's own times. Written beside the package as
/// `<name>.backfill.json` (the package itself stays what the app writes). The backfill reads the package's files for everything else (hashes, assets).
public struct BackfillMetadata: Codable, Equatable {
  public static let currentVersion = 1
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

  public init(source: String, goodnotesDocumentId: String?, notebook: ConvertedNotebook, package: String) {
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
  }

  public static func fileName(forPackage package: String) -> String { (package as NSString).deletingPathExtension + ".backfill.json" }

  public func write(to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(self).write(to: url, options: .atomic)
  }
}
