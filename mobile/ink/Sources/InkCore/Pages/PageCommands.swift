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
