import Foundation

/// A page was added (the toolbar's "add page"): the same page (same id) comes back on redo. The inverse of `InsertPagesCommand`
/// in meaning only: an added page is one page, named "page" in the undo stack.
public struct AddPageCommand: Command {
  private let insert: InsertPagesCommand
  public var name: String { "add page" }
  public var page: Page { insert.pages[0] }

  public init(document: Document, page: Page, at index: Int) {
    insert = InsertPagesCommand(document: document, pages: [page], at: index, name: "add page")
  }

  public func apply(in context: CommandContext) { insert.apply(in: context) }
  public func revert(in context: CommandContext) { insert.revert(in: context) }
}

/// Pages were deleted (the page overview's delete): undo puts them back where they were, with their strokes and images.
///
/// A deleted page's ink stays in the stores (keyed by the page's id, in memory, saved nowhere: the notebook's save drops the files of pages
/// the manifest no longer lists), so undoing a deletion needs nothing but the pages. Applying reads each page's content first (a page
/// the notebook never opened has its strokes only in its file, which the next save removes), so the undo can never come back empty.
public struct DeletePagesCommand: Command {
  public let document: Document
  /// The pages that went, with the index each had, ascending.
  public let removed: [(index: Int, page: Page)]
  public var name: String { removed.count == 1 ? "delete page" : "delete pages" }

  /// nil when nothing can be deleted (no such page, or it would leave the notebook empty).
  public init?(document: Document, ids: Set<PageID>) {
    let hit = document.pages.enumerated().filter { ids.contains($0.element.id) }.map { (index: $0.offset, page: $0.element) }
    guard !hit.isEmpty, hit.count < document.pages.count else { return nil }
    self.document = document
    removed = hit
  }

  public func apply(in context: CommandContext) {
    for entry in removed {
      context.store.ensureLoaded(entry.page.id)
      context.content.images.ensureLoaded(entry.page.id)
    }
    _ = document.removePages(ids: Set(removed.map { $0.page.id }))
  }

  public func revert(in context: CommandContext) {
    // Ascending: every page goes back to the index it had, the pages after it being put back later.
    for entry in removed { document.insertPages([entry.page], at: entry.index) }
  }
}

/// A page moved (the page overview's drag): undo moves it back.
public struct MovePageCommand: Command {
  public let document: Document
  public let from: Int
  public let to: Int
  public var name: String { "move page" }

  /// nil when it would not move.
  public init?(document: Document, from: Int, to: Int) {
    guard document.pages.indices.contains(from) else { return nil }
    let target = min(max(to, 0), document.pages.count - 1)
    guard target != from else { return nil }
    self.document = document
    self.from = from
    self.to = target
  }

  public func apply(in context: CommandContext) { document.movePage(from: from, to: to) }
  public func revert(in context: CommandContext) { document.movePage(from: to, to: from) }
}

/// Pages were duplicated (the page overview's "Duplicate"): each copy goes right after its original, with the original's paper (or PDF page), its
/// strokes and its pictures (new ids), and undo takes the copies out again. The copies keep their ink in the stores while they are out, as a deleted
/// page does, so redo puts the same pages (same ids, same ink) back.
public struct DuplicatePagesCommand: Command {
  public let document: Document
  /// Each copy, the index of its original and its ink and pictures (already new ids).
  public let copies: [(after: Int, page: Page, strokes: [Stroke], images: [ImageItem])]
  public var name: String { copies.count == 1 ? "duplicate page" : "duplicate pages" }

  /// nil when there is nothing to copy. Reads the originals' content first (a page never opened has its ink only in its file).
  public init?(document: Document, ids: Set<PageID>, content: PageContent) {
    var made: [(Int, Page, [Stroke], [ImageItem])] = []
    for (index, original) in document.pages.enumerated() where ids.contains(original.id) {
      content.strokes.ensureLoaded(original.id)
      content.images.ensureLoaded(original.id)
      let copy = Page(size: original.size, background: original.background)
      let strokes = (content.strokes.strokes(on: original.id)?.strokes ?? []).map { Stroke(id: content.strokes.makeStrokeID(), color: $0.color, nodes: $0.nodes) }
      let images = content.images.images(on: original.id).map {
        ImageItem(id: content.images.makeImageID(), asset: $0.asset, pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight, center: $0.center, width: $0.width, angle: $0.angle, crop: $0.crop)
      }
      made.append((index, copy, strokes, images))
    }
    guard !made.isEmpty else { return nil }
    self.document = document
    copies = made
  }

  public func apply(in context: CommandContext) {
    // Ascending originals: every copy lands after its original, the pages after it moving down (a copy's index counts the copies before it).
    for (offset, entry) in copies.enumerated() {
      document.insertPages([entry.page], at: entry.after + 1 + offset)
      if !entry.strokes.isEmpty { _ = context.store.append(contentsOf: entry.strokes, to: entry.page.id) }
      if !entry.images.isEmpty { _ = context.content.images.append(entry.images, to: entry.page.id) }
    }
  }

  public func revert(in context: CommandContext) {
    for entry in copies {
      context.store.removeAll(on: entry.page.id)
      context.content.images.removeAll(on: entry.page.id)
    }
    _ = document.removePages(ids: Set(copies.map { $0.page.id }))
  }
}

/// Selected pages moved together to the start or the end of the notebook (the page overview's "Move"), in their own order; undo restores the old order.
public struct MovePagesCommand: Command {
  public let document: Document
  public let before: [PageID]
  public let after: [PageID]
  public var name: String { "move pages" }

  /// nil when the order would not change.
  public init?(document: Document, ids: Set<PageID>, toStart: Bool) {
    let all = document.pages.map { $0.id }
    let chosen = all.filter { ids.contains($0) }, rest = all.filter { !ids.contains($0) }
    guard !chosen.isEmpty, !rest.isEmpty else { return nil }
    let order = toStart ? chosen + rest : rest + chosen
    guard order != all else { return nil }
    self.document = document
    before = all
    after = order
  }

  public func apply(in context: CommandContext) { document.applyOrder(after) }
  public func revert(in context: CommandContext) { document.applyOrder(before) }
}
