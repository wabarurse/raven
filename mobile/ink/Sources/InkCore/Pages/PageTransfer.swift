import Foundation

/// A page with everything on it, as it travels to another notebook: its paper (or PDF page), its ink and its pictures (the pictures' and the PDF's
/// bytes are named by hash in the notebook's assets: they travel with `assets`, below).
public struct PageBundle: Equatable {
  public var page: Page
  public var strokes: [Stroke]
  public var images: [ImageItem]

  public init(page: Page, strokes: [Stroke] = [], images: [ImageItem] = []) {
    self.page = page
    self.strokes = strokes
    self.images = images
  }

  /// The assets the page refers to: its PDF, and every picture on it.
  public var assetIDs: Set<AssetID> {
    var ids = Set(images.map { $0.asset })
    if let pdf = page.background.pdfPage { ids.insert(pdf.asset) }
    return ids
  }
}

/// Another notebook, as far as moving pages into it goes (the app's library implements it; InkCore knows no library). Both calls are idempotent: a
/// redo receives pages it may already have, an undo discards pages it may already have lost.
public protocol PageTransferDestination: AnyObject {
  /// What the owner calls it (a message: "Moved 2 pages to ...").
  var title: String { get }
  /// Puts the pages at the end of the notebook, with the assets they refer to, copied from `assets` (the moving notebook's) unless already there; the pages'
  /// ink gets stroke ids of the destination's own. Durable when it returns.
  func receive(_ bundles: [PageBundle], assets: AssetStore) throws
  /// Takes the pages with these ids out of the notebook again (the undo of `receive`).
  func discard(pageIDs: [PageID]) throws
}

/// Pages moved to ANOTHER notebook (the page overview's "Move"): they go to the end of that notebook, with their ink, their pictures (crop included)
/// and the assets under them, and out of this one; undo takes them out of the other and puts them back here, in their places, as one step.
///
/// Moving every page leaves this notebook one blank page (a notebook always has one), made when the command is: it is the page undo takes out again.
///
/// `transfer()` is the part that can fail (the other notebook's files): the caller runs it first and performs the command only if it worked, so a
/// failed move changes nothing; the command's own `apply` then finds the pages already there (and a redo puts them there again).
public final class MovePagesToNotebookCommand: Command {
  public let document: Document
  /// The pages that go, with the index each has here, ascending.
  public let removed: [(index: Int, page: Page)]
  public let bundles: [PageBundle]
  /// The page that replaces them when they are every page of this notebook.
  public let replacement: Page?
  public let destination: PageTransferDestination
  private let assets: AssetStore
  private var received = false
  public var name: String { removed.count == 1 ? "move page" : "move pages" }

  /// nil when nothing can move (no such page). Reads the pages' content first (a page this notebook never opened has its ink only in its file).
  public init?(document: Document, ids: Set<PageID>, content: PageContent, assets: AssetStore, destination: PageTransferDestination) {
    let hit = document.pages.enumerated().filter { ids.contains($0.element.id) }.map { (index: $0.offset, page: $0.element) }
    guard !hit.isEmpty else { return nil }
    var made: [PageBundle] = []
    for entry in hit {
      content.strokes.ensureLoaded(entry.page.id)
      content.images.ensureLoaded(entry.page.id)
      made.append(PageBundle(page: entry.page, strokes: content.strokes.strokes(on: entry.page.id)?.strokes ?? [], images: content.images.images(on: entry.page.id)))
    }
    self.document = document
    removed = hit
    bundles = made
    replacement = hit.count == document.pages.count ? document.makeNewPage() : nil
    self.assets = assets
    self.destination = destination
  }

  /// Puts the pages in the other notebook (nothing here changes). Throws when the other notebook cannot take them.
  public func transfer() throws {
    try destination.receive(bundles, assets: assets)
    received = true
  }

  public func apply(in context: CommandContext) {
    if !received { try? transfer() }
    if let replacement { document.insertPages([replacement], at: document.pages.count) }
    _ = document.removePages(ids: Set(removed.map { $0.page.id }))
  }

  public func revert(in context: CommandContext) {
    // Ascending: every page goes back to the index it had, the pages after it being put back later; the replacement (always last) goes after.
    for entry in removed { document.insertPages([entry.page], at: entry.index) }
    if let replacement { _ = document.removePages(ids: [replacement.id]) }
    try? destination.discard(pageIDs: bundles.map { $0.page.id })
    received = false
  }
}
