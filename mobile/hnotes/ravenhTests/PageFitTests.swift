import CoreGraphics
import XCTest
@testable import ravenh

/// `PageFit` (canvas feedback rounds 3 and 4): the paged notebook's resting
/// fit — the page is `minimumPageWidthFraction` of the viewport's width,
/// centred, its top flush under the tool bar.
final class PageFitTests: XCTestCase {
  // An 11" iPad: natural page width 834 − 2 × 16.
  private let page: CGFloat = 802

  private let f = PageFit.minimumPageWidthFraction

  func testTheMinimumPageIsNarrowerThanTheViewportGoodNotesStyle() {
    // One tunable constant: 0.82 was "still too big" (2026-11-09) — now 0.65 of the width.
    XCTAssertEqual(f, 0.65, accuracy: 0.0001)
    XCTAssertGreaterThanOrEqual(f, 0.6); XCTAssertLessThan(f, 0.82)
  }

  func testTheFitIsTheFractionOfTheViewportWidthInEitherOrientation() {
    XCTAssertEqual(PageFit.zoom(viewportWidth: 834, pageWidth: page) * page, 834 * f, accuracy: 0.0001)
    XCTAssertEqual(PageFit.zoom(viewportWidth: 1194, pageWidth: page) * page, 1194 * f, accuracy: 0.0001)
    // An iPhone (393pt: natural 361).
    XCTAssertEqual(PageFit.zoom(viewportWidth: 393, pageWidth: 361), 393.0 * f / 361, accuracy: 0.0001)
    // Narrower than round 3's edge-to-edge fit, still bigger than the old 0.5 floor.
    XCTAssertLessThan(PageFit.zoom(viewportWidth: 834, pageWidth: page) * page, 834)
    XCTAssertGreaterThan(PageFit.zoom(viewportWidth: 834, pageWidth: page), 0.5)
    // No size yet: a neutral zoom, never a division by zero.
    XCTAssertEqual(PageFit.zoom(viewportWidth: 0, pageWidth: page), 1)
    XCTAssertEqual(PageFit.zoom(viewportWidth: 834, pageWidth: 0), 1)
  }

  func testAResizeRefitsAPageAtRestAndKeepsAZoomedInOne() {
    let portrait = PageFit.zoom(viewportWidth: 834, pageWidth: page)
    let landscape = PageFit.zoom(viewportWidth: 1194, pageWidth: page)
    // First layout: straight to the fit.
    XCTAssertEqual(PageFit.zoomAfterResize(committed: 1, previousFit: nil, newFit: portrait, maxZoom: 5), portrait, accuracy: 0.0001)
    // At rest at the fit: rotation re-fits, both ways.
    XCTAssertEqual(PageFit.zoomAfterResize(committed: portrait, previousFit: portrait, newFit: landscape, maxZoom: 5), landscape, accuracy: 0.0001)
    XCTAssertEqual(PageFit.zoomAfterResize(committed: landscape, previousFit: landscape, newFit: portrait, maxZoom: 5), portrait, accuracy: 0.0001)
    // Zoomed in: the zoom is kept…
    XCTAssertEqual(PageFit.zoomAfterResize(committed: 3, previousFit: portrait, newFit: landscape, maxZoom: 5), 3, accuracy: 0.0001)
    // …unless the new fit is bigger than it.
    XCTAssertEqual(PageFit.zoomAfterResize(committed: (portrait + landscape) / 2, previousFit: portrait, newFit: landscape, maxZoom: 5), landscape, accuracy: 0.0001)
    // Never past maxZoom — but never below the fit either, even on a huge viewport.
    XCTAssertEqual(PageFit.zoomAfterResize(committed: 7, previousFit: 1, newFit: 1.1, maxZoom: 5), 5, accuracy: 0.0001)
    XCTAssertEqual(PageFit.zoomAfterResize(committed: 1, previousFit: 1, newFit: 6, maxZoom: 5), 6, accuracy: 0.0001)
  }

  func testTheFirstPageStartsFlushAndEachNextOneAGapLower() {
    XCTAssertEqual(PageFit.pageTop(index: 0, pageHeight: 1000, gap: 24), 0)
    XCTAssertEqual(PageFit.pageTop(index: 1, pageHeight: 1000, gap: 24), 1024)
    XCTAssertEqual(PageFit.pageTop(index: 3, pageHeight: 1000, gap: 24), 3072)
  }

  func testInsetsCentreAcrossAndHangFromTheTop() {
    // A short document narrower than the viewport (mid rubber band): centred across, slack below.
    let short = PageFit.insets(content: CGSize(width: 600, height: 700), viewport: CGSize(width: 834, height: 1100))
    XCTAssertEqual(short.left, 117); XCTAssertEqual(short.right, 117)
    XCTAssertEqual(short.top, 0); XCTAssertEqual(short.bottom, 400)
    // At the fit (a two-page document, taller than the viewport): equal side margins, the
    // top flush (no inset above), nothing below.
    let width = 834 * f
    let fit = PageFit.insets(content: CGSize(width: width, height: width * 11 / 8.5 * 2), viewport: CGSize(width: 834, height: 1100))
    XCTAssertEqual(fit.left, 834 * (1 - f) / 2, accuracy: 0.0001); XCTAssertEqual(fit.right, fit.left, accuracy: 0.0001)
    XCTAssertGreaterThan(fit.left, 50)
    XCTAssertEqual(fit.top, 0); XCTAssertEqual(fit.bottom, 0)
    // Edge to edge: no side insets.
    let full = PageFit.insets(content: CGSize(width: 834, height: 2200), viewport: CGSize(width: 834, height: 1100))
    XCTAssertEqual(full.left, 0); XCTAssertEqual(full.right, 0)
    // Zoomed in (overflows both axes): no insets.
    let zoomed = PageFit.insets(content: CGSize(width: 1600, height: 2200), viewport: CGSize(width: 834, height: 1100))
    XCTAssertEqual(zoomed.left, 0); XCTAssertEqual(zoomed.bottom, 0)
  }
}
