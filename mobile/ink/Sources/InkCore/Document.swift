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

/// The paper templates a page can be created from (the factory: a name in, a `PaperSpec` out).
/// Later steps add lined, dotted and imported-PDF papers here without touching the renderer's
/// callers.
public enum PaperTemplate: String, CaseIterable {
  case blank
  case grid

  public static let darkFill = RGBA(hex: 0x2B2B2B)
  public static let gridLine = RGBA(hex: 0x4A4A4F)

  public func makePaper() -> PaperSpec {
    switch self {
    case .blank:
      return PaperSpec(fill: Self.darkFill, ruling: .none)
    case .grid:
      // 37.4 cells across the page width, like ravenh's GoodNotes-style grid.
      return PaperSpec(fill: Self.darkFill, ruling: .grid(spacing: PageSize.a4.x / 37.4, lineWidth: 0.7, color: Self.gridLine))
    }
  }
}

public enum PageSize {
  /// A4 in points (595.28 x 841.89), rounded: the unit every page is measured in.
  public static let a4 = Vec2(595, 842)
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
  public var paper: PaperSpec

  public init(id: PageID = PageID(), size: Vec2 = PageSize.a4, paper: PaperSpec = PaperTemplate.grid.makePaper()) {
    self.id = id
    self.size = size
    self.paper = paper
  }
}

public enum DocumentChange: Equatable {
  case pageAdded(index: Int)
  /// The whole notebook was swapped (another file was loaded).
  case pagesReplaced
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

  /// A notebook of `count` pages from one template.
  public convenience init(pageCount: Int, template: PaperTemplate = .grid) {
    self.init(pages: (0..<max(pageCount, 1)).map { _ in Page(paper: template.makePaper()) })
  }

  /// Swaps the whole notebook (loading a file). An empty list keeps one blank page: a notebook always has one.
  public func replacePages(_ new: [Page]) {
    pages = new.isEmpty ? [Page(paper: PaperTemplate.grid.makePaper())] : new
    observers.notify { $0.document(self, didChange: .pagesReplaced) }
  }

  /// Appends a page like the last one (same size and paper) and tells the observers.
  @discardableResult
  public func addPage() -> Page {
    let last = pages.last
    let page = Page(size: last?.size ?? PageSize.a4, paper: last?.paper ?? PaperTemplate.grid.makePaper())
    pages.append(page)
    let index = pages.count - 1
    observers.notify { $0.document(self, didChange: .pageAdded(index: index)) }
    return page
  }
}
