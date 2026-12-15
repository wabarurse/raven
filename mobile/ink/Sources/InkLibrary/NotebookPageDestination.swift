import Foundation
import InkCore

/// Another notebook of the library, as the page overview's "Move" sees it: pages are written straight into its package (the engine's own
/// `NotebookStorage`, the assets by hash in its `assets/`), and the library is told, so the notebook is a local change for the sync and its cover
/// and count follow. The notebook is not open (only one is, the one the pages leave).
///
/// `.newNotebook` makes the notebook with the first `receive` (its pages are the moved ones, no blank page) and `discard` (an undo) deletes it
/// again; a redo makes a new one.
public final class NotebookPageDestination: PageTransferDestination {
  public enum Target {
    case existing(UUID)
    case newNotebook(title: String, template: PageTemplate)
  }

  private let library: NotebookLibrary
  private let target: Target
  /// The notebook the pages went to (a new one is known once it is made).
  public private(set) var notebookID: UUID?
  public private(set) var displayTitle: String

  public var title: String { displayTitle }

  public init(library: NotebookLibrary, target: Target) {
    self.library = library
    self.target = target
    switch target {
    case .existing(let id):
      notebookID = id
      displayTitle = library.record(id)?.title ?? "Notebook"
    case .newNotebook(let title, _):
      displayTitle = title
    }
  }

  public func receive(_ bundles: [PageBundle], assets: AssetStore) throws {
    var blank: PageID?
    let id: UUID
    switch (target, notebookID) {
    case (_, let known?):
      id = known
    case (.newNotebook(let title, let template), nil):
      let record = try library.create(title: title, template: template)
      id = record.id
      notebookID = id
      blank = try NotebookStorage.open(at: library.packageURL(id), makePages: { [] }).pages.first?.id
    case (.existing(let known), nil):
      id = known
    }
    let package = library.packageURL(id)
    guard FileManager.default.fileExists(atPath: package.appendingPathComponent(NotebookPackage.manifestName).path) else { throw NotebookLibrary.Failure.missing(id) }
    let opened = try NotebookStorage.open(at: package, makePages: { [] })
    // The assets first: a page file never names an asset that is not there.
    let store = DirectoryAssetStore(notebook: package)
    for bundle in bundles {
      for asset in bundle.assetIDs where !store.contains(asset) { _ = try store.put(try assets.data(for: asset)) }
    }
    // Pages already there (a redo) are replaced, not doubled; the first page of a notebook made for the move was only its blank placeholder.
    let moving = Set(bundles.map { $0.page.id })
    var pages = opened.pages.filter { !moving.contains($0.id) && $0.id != blank }
    var content: [PageID: NotebookStorage.PageSnapshot] = [:]
    var next = opened.storage.nextStrokeID
    for bundle in bundles {
      // The ink gets ids of this notebook (they are unique within a notebook); pieces of one stroke keep sharing a group.
      var mapped: [StrokeID: StrokeID] = [:]
      for stroke in bundle.strokes {
        mapped[stroke.id] = StrokeID(next)
        next += 1
      }
      let strokes = bundle.strokes.map { Stroke(id: mapped[$0.id]!, color: $0.color, nodes: $0.nodes, group: mapped[$0.group] ?? mapped[$0.id]) }
      content[bundle.page.id] = NotebookStorage.PageSnapshot(strokes: strokes, images: bundle.images)
      pages.append(bundle.page)
    }
    try opened.storage.write(pages: pages, content: content)
    library.noteSaved(id, summary: NotebookSummary(pages: pages))
  }

  public func discard(pageIDs: [PageID]) throws {
    guard let id = notebookID else { return }
    if case .newNotebook = target {
      // The notebook the move made goes again.
      library.delete(id)
      notebookID = nil
      return
    }
    let package = library.packageURL(id)
    guard FileManager.default.fileExists(atPath: package.appendingPathComponent(NotebookPackage.manifestName).path) else { return }
    let opened = try NotebookStorage.open(at: package, makePages: { [] })
    let going = Set(pageIDs)
    let pages = opened.pages.filter { !going.contains($0.id) }
    guard pages.count != opened.pages.count, !pages.isEmpty else { return }
    try opened.storage.write(pages: pages, content: [:])
    library.noteSaved(id, summary: NotebookSummary(pages: pages))
  }
}
