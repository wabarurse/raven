import Foundation

/// Straight (non-premultiplied) sRGB colour, components 0...1. Plain data so the model stays
/// free of UIKit and Metal; the renderer converts it.
public struct RGBA: Hashable {
  public var r: Double, g: Double, b: Double, a: Double

  public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
    self.r = r; self.g = g; self.b = b; self.a = a
  }

  /// `0xRRGGBB`.
  public init(hex: UInt32, alpha: Double = 1) {
    self.init(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255, alpha)
  }
}

/// How a page is ruled. Data only: the renderer decides how to draw each case.
public enum Ruling: Hashable {
  case none
  /// Square grid. `spacing` and `lineWidth` are page units, so the grid zooms with the page.
  case grid(spacing: Double, lineWidth: Double, color: RGBA)
  /// Horizontal rules only, at the grid's pitch (ravenh's legacy "lined").
  case lined(spacing: Double, lineWidth: Double, color: RGBA)
}

/// What a page's paper looks like: a fill and a ruling. Everything is in page units.
public struct PaperSpec: Hashable {
  public var fill: RGBA
  public var ruling: Ruling

  public init(fill: RGBA, ruling: Ruling) {
    self.fill = fill
    self.ruling = ruling
  }
}

/// The first two papers ravenink shipped (dark blank and dark grid), kept for callers that name
/// them. The full set is `PageTemplate` (ravenh's blank/grid/lined × light/dark, from its strings).
public enum PaperTemplate: String, CaseIterable {
  case blank
  case grid

  public static let darkFill = PagePalette.ravenh.darkFill
  public static let gridLine = PagePalette.ravenh.darkLine

  public var pageTemplate: PageTemplate { self == .blank ? .blankDark : .gridDark }

  public func makePaper() -> PaperSpec { pageTemplate.paper(pageWidth: PageSize.standard.x) }
}

public enum PageSize {
  /// A4 in points (595.28 x 841.89), rounded. No longer the default (see `letter`).
  public static let a4 = Vec2(595, 842)
  /// US Letter in points, ravenh's page (its 8.5 : 11 aspect), the unit every page is measured in.
  public static let letter = Vec2(612, 792)
  /// The size a new page has.
  public static let standard = letter
}

public struct PageID: Hashable {
  public let raw: UUID
  public init(_ raw: UUID = UUID()) { self.raw = raw }
}

/// One page. Everything on it, now and later (strokes, images), lives in this page's own unit
/// space: origin top-left, y down, zoom and pan unknown to it.
public struct Page: Equatable {
  public let id: PageID
  public var size: Vec2
  /// What is under the page's content (a template today, an imported PDF in step 7).
  public private(set) var background: PageBackground
  /// The paper the renderer draws: derived from `background` and the page's width.
  public private(set) var paper: PaperSpec

  public init(id: PageID = PageID(), size: Vec2 = PageSize.standard, background: PageBackground) {
    self.id = id
    self.size = size
    self.background = background
    paper = background.paper(pageWidth: size.x)
  }

  public init(id: PageID = PageID(), size: Vec2 = PageSize.standard, paper: PaperSpec = PageTemplate.gridDark.paper(pageWidth: PageSize.standard.x)) {
    self.init(id: id, size: size, background: .custom(paper))
  }

  /// Replaces the background; the paper follows.
  public mutating func setBackground(_ background: PageBackground) {
    self.background = background
    paper = background.paper(pageWidth: size.x)
  }
}

public enum DocumentChange: Equatable {
  case pageAdded(index: Int)
  /// The whole notebook was swapped (another file was loaded).
  case pagesReplaced
  /// A page's background changed (its template was switched); the layout is the same.
  case pageChanged(index: Int)
  /// The template of pages added next changed (nothing on screen did); a saved notebook keeps it.
  case newPageTemplateChanged
  /// `count` pages went in at `index` (an imported PDF); the pages after them moved down.
  case pagesInserted(index: Int, count: Int)
  /// `count` pages that were at `index` went out (the undo of an import; a deletion removes one run at a time, last run first).
  case pagesRemoved(index: Int, count: Int)
  /// The page at `from` now sits at `to` (the page overview's reorder).
  case pageMoved(from: Int, to: Int)
}

/// Observer protocol for document changes: the view re-lays-out and redraws, a page counter updates.
public protocol DocumentObserver: AnyObject {
  func document(_ document: Document, didChange change: DocumentChange)
}

/// The notebook: an ordered list of pages. A reference type because the view, the HUD and later
/// the tools all watch the same one.
public final class Document {
  public private(set) var pages: [Page]
  public let observers = ObserverList<DocumentObserver>()

  public init(pages: [Page]) {
    self.pages = pages
  }

  /// The template the next added page gets (pull to add uses it).
  public var newPageTemplate: PageTemplate = .gridDark

  /// A notebook of `count` pages from one template (also the template of pages added later).
  public convenience init(pageCount: Int, template: PageTemplate) {
    self.init(pages: (0..<max(pageCount, 1)).map { _ in Page(background: .template(template)) })
    newPageTemplate = template
  }

  public convenience init(pageCount: Int, template: PaperTemplate = .grid) {
    self.init(pageCount: pageCount, template: template.pageTemplate)
  }

  /// Swaps the whole notebook (loading a file). An empty list keeps one page of the new-page template: a notebook always has one.
  /// `newPageTemplate` (when given) becomes the template of pages added next.
  public func replacePages(_ new: [Page], newPageTemplate template: PageTemplate? = nil) {
    if let template { newPageTemplate = template }
    pages = new.isEmpty ? [Page(background: .template(newPageTemplate))] : new
    observers.notify { $0.document(self, didChange: .pagesReplaced) }
  }

  /// A new page, not in the notebook yet (the header's "new page" puts it in through a command, so it can be undone). Its paper is `template` when
  /// given, else the template of the page before `index` (the last page when nil: a quick new page is a copy of the page above), else, when that page
  /// has none (a PDF or scanned page), `newPageTemplate`. The size follows the page before unless that is a PDF page: a page added after a PDF page is
  /// an ordinary page (Letter), not another page of the PDF's size.
  public func makeNewPage(after index: Int? = nil, template: PageTemplate? = nil) -> Page {
    let before = index.flatMap { pages.indices.contains($0) ? pages[$0] : nil } ?? pages.last
    let size = before.flatMap { $0.background.isPDF ? nil : $0.size } ?? PageSize.standard
    return Page(size: size, background: .template(template ?? before?.background.template ?? newPageTemplate))
  }

  /// Makes `template` the one pages added next get (pull to add, a PDF page's successor), and tells the observers so a save keeps it.
  public func setNewPageTemplate(_ template: PageTemplate) {
    guard newPageTemplate != template else { return }
    newPageTemplate = template
    observers.notify { $0.document(self, didChange: .newPageTemplateChanged) }
  }

  /// Appends a page of `newPageTemplate` and tells the observers.
  @discardableResult
  public func addPage() -> Page {
    // (Pull to add: the notebook's default template, not a copy of the last page's paper.)
    let page = makeNewPage(template: newPageTemplate)
    pages.append(page)
    let index = pages.count - 1
    observers.notify { $0.document(self, didChange: .pageAdded(index: index)) }
    return page
  }

  /// Gives page `index` a template, and (`andNewPages`) makes it the template of pages added next.
  public func setTemplate(_ template: PageTemplate, forPageAt index: Int, andNewPages: Bool = true) {
    var newPageTemplateChanged = false
    if andNewPages, newPageTemplate != template {
      newPageTemplate = template
      newPageTemplateChanged = true
    }
    // A PDF page keeps its PDF: the picker changes the template of pages added next, and of every page that has one.
    if pages.indices.contains(index), !pages[index].background.isPDF, pages[index].background != .template(template) {
      pages[index].setBackground(.template(template))
      observers.notify { $0.document(self, didChange: .pageChanged(index: index)) }
    }
    if newPageTemplateChanged { observers.notify { $0.document(self, didChange: .newPageTemplateChanged) } }
  }

  // MARK: Inserting and removing pages (an imported PDF, and its undo)

  /// Puts `new` into the notebook at `index` (clamped to 0...count) and tells the observers.
  public func insertPages(_ new: [Page], at index: Int) {
    guard !new.isEmpty else { return }
    let at = min(max(index, 0), pages.count)
    pages.insert(contentsOf: new, at: at)
    observers.notify { $0.document(self, didChange: .pagesInserted(index: at, count: new.count)) }
  }

  /// Takes the pages with these ids out, keeping at least one page (a notebook always has one: nothing is removed if that would leave
  /// none). Returns the index of the first page removed and how many went; nil when none did.
  @discardableResult
  public func removePages(ids: Set<PageID>) -> (index: Int, count: Int)? {
    let doomed = pages.indices.filter { ids.contains(pages[$0].id) }
    guard let first = doomed.first, doomed.count < pages.count else { return nil }
    // One notification per run of neighbours, the last run first (so every index told is still right when it is read).
    var runs: [(index: Int, count: Int)] = []
    for index in doomed {
      if let last = runs.last, last.index + last.count == index { runs[runs.count - 1].count += 1 } else { runs.append((index, 1)) }
    }
    for run in runs.reversed() {
      pages.removeSubrange(run.index..<(run.index + run.count))
      observers.notify { $0.document(self, didChange: .pagesRemoved(index: run.index, count: run.count)) }
    }
    return (first, doomed.count)
  }

  /// Puts the pages in this order (the ids of exactly the notebook's pages), one move at a time, each told to the observers.
  public func applyOrder(_ order: [PageID]) {
    guard order.count == pages.count, Set(order) == Set(pages.map { $0.id }) else { return }
    for (target, id) in order.enumerated() where pages[target].id != id {
      if let from = pages.firstIndex(where: { $0.id == id }) { movePage(from: from, to: target) }
    }
  }

  /// Moves the page at `from` so it sits at `to` (both clamped to the notebook); false when nothing moved.
  @discardableResult
  public func movePage(from: Int, to: Int) -> Bool {
    guard pages.indices.contains(from) else { return false }
    let target = min(max(to, 0), pages.count - 1)
    guard target != from else { return false }
    let page = pages.remove(at: from)
    pages.insert(page, at: target)
    observers.notify { $0.document(self, didChange: .pageMoved(from: from, to: target)) }
    return true
  }
}
