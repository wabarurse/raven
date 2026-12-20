import Foundation
import InkCore

/// Writes a converted notebook as a package in a staging directory, with the same writer the app uses (`NotebookStorage`, `DirectoryAssetStore`), and reads it
/// back to check it. Nothing is in the library until the importer adopts the directory.
public struct NotebookAssembler {
  public static let unreadDirectory = "import-failed"

  public init() {}

  /// The assets are put by the converter through `assetStore(at:)` into the same directory; this writes pages, strokes, pictures and the manifest.
  public func write(_ notebook: ConvertedNotebook, to directory: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let pages = notebook.pages.map { $0.page }
    let (storage, _) = try NotebookStorage.open(at: directory, makePages: { pages }, newPageTemplate: notebook.newPageTemplate)
    var content: [PageID: NotebookStorage.PageSnapshot] = [:]
    for page in notebook.pages { content[page.page.id] = NotebookStorage.PageSnapshot(strokes: page.strokes, images: page.images) }
    try storage.write(pages: pages, content: content, newPageTemplate: notebook.newPageTemplate)
    if !notebook.unread.isEmpty {
      let failed = directory.appendingPathComponent(Self.unreadDirectory)
      try fm.createDirectory(at: failed, withIntermediateDirectories: true)
      for file in notebook.unread { try file.data.write(to: failed.appendingPathComponent(file.pageID + ".drawing"), options: .atomic) }
    }
  }

  public static func assetStore(at directory: URL) -> DirectoryAssetStore { DirectoryAssetStore(notebook: directory) }

  public struct Verification: Equatable {
    public var pages: Int
    public var strokes: Int
    public var images: Int
  }

  /// Reads the package back and counts what is in it.
  public func verify(_ directory: URL) throws -> Verification {
    let contents = try NotebookStorage.readAll(at: directory)
    return Verification(
      pages: contents.pages.count, strokes: contents.strokes.values.reduce(0) { $0 + $1.count }, images: contents.images.values.reduce(0) { $0 + $1.count })
  }
}
