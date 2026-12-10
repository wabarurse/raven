import Foundation

/// Pages went into the notebook (an imported PDF): one undo step takes them all out again, redo puts back the same pages (same ids).
///
/// It needs the document, which `CommandContext` (the content of pages) does not carry, so the command holds it. Taking the pages out
/// on undo loses nothing: they are the last thing done to them (every later edit of their ink was undone first, the stack being a
/// stack), so they are as empty as when they came in. The PDF's file stays in the notebook's assets (no garbage collection yet).
public struct InsertPagesCommand: Command {
  public let document: Document
  public let pages: [Page]
  public let index: Int
  public let name: String

  public init(document: Document, pages: [Page], at index: Int, name: String = "pdf") {
    self.document = document
    self.pages = pages
    self.index = index
    self.name = name
  }

  public func apply(in context: CommandContext) { document.insertPages(pages, at: index) }

  public func revert(in context: CommandContext) { _ = document.removePages(ids: Set(pages.map { $0.id })) }
}
