import Foundation
import InkCore

/// Writes a converted notebook as a ravenink package (`name.inkbook`) with the same writer the app saves with, so nothing about the on-disk format is
/// reimplemented here: `NotebookStorage` (manifest and page files) and `DirectoryAssetStore` (files named by their SHA-256).
public enum NotebookWriter {
  public enum Failure: Error, Equatable, CustomStringConvertible {
    case exists(String)
    case readBackMismatch(String)

    public var description: String {
      switch self {
      case .exists(let path): return "\(path) already exists (use --overwrite to replace it)"
      case .readBackMismatch(let what): return "the written package does not read back the same: \(what)"
      }
    }
  }

  /// Writes the package at `url` and reads it back to check it (page, stroke and image counts and every asset). `overwrite` removes a package already there.
  @discardableResult
  public static func write(_ notebook: ConvertedNotebook, to url: URL, overwrite: Bool = false) throws -> URL {
    let fm = FileManager.default
    if fm.fileExists(atPath: url.path) {
      guard overwrite else { throw Failure.exists(url.path) }
      try fm.removeItem(at: url)
    }
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let assets = DirectoryAssetStore(notebook: url)
    for (id, data) in notebook.assets {
      guard try assets.put(data) == id else { throw Failure.readBackMismatch("asset \(id)") }
    }
    let template = notebook.pages.first?.background.template ?? .gridDark
    let (storage, _) = try NotebookStorage.open(at: url, makePages: { notebook.pages }, newPageTemplate: template)
    try storage.write(pages: notebook.pages, content: notebook.content, newPageTemplate: template)
    try verify(notebook, at: url)
    return url
  }

  static func verify(_ notebook: ConvertedNotebook, at url: URL) throws {
    let back = try NotebookStorage.readAll(at: url)
    guard back.pages == notebook.pages else { throw Failure.readBackMismatch("pages") }
    for page in notebook.pages {
      let want = notebook.content[page.id]
      guard (back.strokes[page.id] ?? []) == (want?.strokes ?? []) else { throw Failure.readBackMismatch("strokes of page \(page.id.raw)") }
      guard (back.images[page.id] ?? []).count == (want?.images.count ?? 0) else { throw Failure.readBackMismatch("images of page \(page.id.raw)") }
    }
    let store = DirectoryAssetStore(notebook: url)
    for id in notebook.assets.keys { _ = try store.data(for: id) }
  }
}
