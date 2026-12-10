import Foundation

/// Where one page sits in notebook space (page units, y down, origin at the top-left of the
/// notebook's content).
public struct PageFrame: Equatable {
  public let index: Int
  public let id: PageID
  public let rect: Rect
}

/// Spacing around and between pages, in page units, and how wide the page is at the fit.
public struct LayoutMetrics: Equatable {
  /// ravenh's gap is 24 pt on a 802 pt natural page (3 % of the page width): 18 units on Letter.
  public var pageGap: Double
  public var topPadding: Double
  public var bottomPadding: Double
  /// The page's width at the fit as a fraction of the viewport's width (`PageFit`).
  public var fitWidthFraction: Double

  public init(pageGap: Double = 18, topPadding: Double = 20, bottomPadding: Double = 20, fitWidthFraction: Double = PageFit.minimumPageWidthFraction) {
    self.pageGap = pageGap
    self.topPadding = topPadding
    self.bottomPadding = bottomPadding
    self.fitWidthFraction = fitWidthFraction
  }

  public static let standard = LayoutMetrics()
}

/// A vertical stack of pages, each centred on the notebook's widest page. A value: build a new
/// one when the document changes. Zoom and viewport are not its business.
public struct NotebookLayout: Equatable {
  public let frames: [PageFrame]
  /// Everything a camera may look at: the pages plus the top and bottom padding.
  public let content: Rect
  public let metrics: LayoutMetrics

  public init(pages: [Page], metrics: LayoutMetrics = .standard) {
    self.metrics = metrics
    let width = pages.map { $0.size.x }.max() ?? 0
    var y = metrics.topPadding
    var frames: [PageFrame] = []
    frames.reserveCapacity(pages.count)
    for (index, page) in pages.enumerated() {
      let rect = Rect(x: (width - page.size.x) / 2, y: y, width: page.size.x, height: page.size.y)
      frames.append(PageFrame(index: index, id: page.id, rect: rect))
      y += page.size.y + metrics.pageGap
    }
    // `y` ends one gap past the last page; the bottom padding replaces that gap.
    let bottom = pages.isEmpty ? metrics.topPadding : y - metrics.pageGap + metrics.bottomPadding
    self.frames = frames
    self.content = Rect(x: 0, y: 0, width: width, height: bottom)
  }

  public init(document: Document, metrics: LayoutMetrics = .standard) {
    self.init(pages: document.pages, metrics: metrics)
  }

  /// The frames that overlap `rect` (notebook space), in order. Binary search on the stacked
  /// y positions, so a notebook of thousands of pages costs a handful of comparisons.
  public func visibleFrames(in rect: Rect) -> ArraySlice<PageFrame> {
    // First frame whose bottom is below rect's top.
    var lo = 0, hi = frames.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if frames[mid].rect.maxY <= rect.minY { lo = mid + 1 } else { hi = mid }
    }
    var end = lo
    while end < frames.count, frames[end].rect.minY < rect.maxY { end += 1 }
    return frames[lo..<end].filter { $0.rect.intersects(rect) }[...]
  }

  /// The index of the page nearest to a notebook-space y (for the HUD and "scroll to page").
  public func nearestPageIndex(toY y: Double) -> Int {
    guard !frames.isEmpty else { return 0 }
    var best = 0
    var bestDistance = Double.infinity
    for frame in visibleCandidates(aroundY: y) {
      let d = y < frame.rect.minY ? frame.rect.minY - y : (y > frame.rect.maxY ? y - frame.rect.maxY : 0)
      if d < bestDistance { bestDistance = d; best = frame.index }
    }
    return best
  }

  private func visibleCandidates(aroundY y: Double) -> ArraySlice<PageFrame> {
    let near = visibleFrames(in: Rect(x: 0, y: y - 1, width: max(content.width, 1), height: 2))
    return near.isEmpty ? frames[...] : near
  }
}
