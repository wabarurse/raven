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

  /// Appends a page of `newPageTemplate` and tells the observers.
  @discardableResult
  public func addPage() -> Page {
    let page = Page(size: pages.last?.size ?? PageSize.standard, background: .template(newPageTemplate))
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
    if pages.indices.contains(index), pages[index].background != .template(template) {
      pages[index].setBackground(.template(template))
      observers.notify { $0.document(self, didChange: .pageChanged(index: index)) }
    }
    if newPageTemplateChanged { observers.notify { $0.document(self, didChange: .newPageTemplateChanged) } }
  }
}
