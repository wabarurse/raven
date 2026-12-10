import XCTest
@testable import InkCore

/// Where the notebook opens: ravenh's fit (the page is 0.65 of the viewport's width, centred),
/// in portrait and landscape on an iPad Pro 11, and what stays relative to it.
final class OpenCameraTests: XCTestCase {
  let portrait = Vec2(834, 1194)
  let landscape = Vec2(1194, 834)

  func session(_ viewport: Vec2, pages: Int = 5) -> NotebookSession {
    NotebookSession(document: Document(pageCount: pages, template: PageTemplate.gridDark), viewport: viewport)
  }

  /// The page's on-screen rectangle at the opening camera, in view points.
  func firstPageOnScreen(_ viewport: Vec2) -> (left: Double, width: Double, top: Double, zoom: Double) {
    let s = session(viewport)
    let camera = s.movement.camera
    let frame = s.layout.frames[0].rect
    let origin = camera.viewPoint(fromNotebook: frame.origin)
    return (origin.x, frame.width * camera.zoom, origin.y, camera.zoom)
  }

  func testPortraitOpensWithThePageAtRavenhsWidth() {
    let page = firstPageOnScreen(portrait)
    // 0.65 of 834 = 542.1 pt, was 834 pt (edge to edge).
    XCTAssertEqual(page.width, 834 * 0.65, accuracy: 1e-9)
    XCTAssertEqual(page.width, 542.1, accuracy: 0.05)
    XCTAssertEqual(page.left, 834 * 0.175, accuracy: 1e-9, "equal side margins of 17.5 %")
    XCTAssertEqual(834 - page.left - page.width, page.left, accuracy: 1e-9)
    XCTAssertEqual(page.zoom, 834 * 0.65 / 612, accuracy: 1e-12)
    // The top padding is the only thing above the first page: 20 units, 17.7 pt.
    XCTAssertEqual(page.top, 20 * page.zoom, accuracy: 1e-9)
  }

  func testLandscapeOpensWithThePageAtRavenhsWidth() {
    let page = firstPageOnScreen(landscape)
    XCTAssertEqual(page.width, 1194 * 0.65, accuracy: 1e-9)
    XCTAssertEqual(page.width, 776.1, accuracy: 0.05)
    XCTAssertEqual(page.left, 1194 * 0.175, accuracy: 1e-9)
    XCTAssertEqual(page.top, 20 * page.zoom, accuracy: 1e-9)
  }

  func testOnScreenWidthMatchesRavenhOnTheSameDevice() {
    // ravenh: zoom = viewport * 0.65 / (min(screen) - 2 * 16) on a page of that natural width, so
    // the page is viewport * 0.65 points wide, whatever the device and orientation.
    for viewport in [portrait, landscape, Vec2(820, 1180), Vec2(393, 852)] {
      let natural = min(viewport.x, viewport.y) - 32
      let ravenhZoom = viewport.x * 0.65 / natural
      XCTAssertEqual(natural * ravenhZoom, firstPageOnScreen(viewport).width, accuracy: 1e-9, "\(viewport)")
    }
  }

  func testTheGapBetweenPagesIsRavenhsOnTheScreen() {
    // ravenh: 24 natural points x its fit zoom = 16.2 pt (portrait) and 23.2 pt (landscape).
    for (viewport, ravenhGap) in [(portrait, 24 * 834 * 0.65 / 802), (landscape, 24 * 1194 * 0.65 / 802)] {
      let s = session(viewport)
      let gap = s.layout.metrics.pageGap * s.movement.camera.zoom
      XCTAssertEqual(gap, ravenhGap, accuracy: 0.6, "\(viewport)")
    }
  }

  func testMinZoomIsTheFitAndMaxZoomKeepsStepOnesAbsoluteMaximum() {
    for viewport in [portrait, landscape] {
      let limits = session(viewport).movement.limits
      XCTAssertEqual(limits.minZoom, limits.fitZoom)
      // Step 1 allowed 6 x an edge-to-edge A4 page: viewport / 595 x 6 pt per page unit. The 0.65
      // fit does not lower it (6 x the new fit would be 5.3 pt per unit in portrait).
      XCTAssertEqual(limits.maxZoom, viewport.x / 595 * 6, accuracy: 1e-12)
      XCTAssertEqual(limits.maxZoom / limits.fitZoom, 612 / (595.0 / 6 * 0.65), accuracy: 1e-9)
      // Not below ravenh's: 5 x its natural page (short screen side - 32) over 612 Letter units.
      XCTAssertGreaterThan(limits.maxZoom, 5 * (834.0 - 32) / 612)
    }
  }

  func testNarrowerThanTheScreenUntilItIsZoomedPastTheScreenWidth() {
    let limits = session(portrait).movement.limits
    // Up to 1/0.65 = 1.54 x the fit the page is still narrower than the screen: it stays centred.
    XCTAssertTrue(limits.centreRange(axis: 0, zoom: limits.fitZoom * 1.5).isPoint)
    XCTAssertFalse(limits.centreRange(axis: 0, zoom: limits.fitZoom * 1.6).isPoint)
  }

  func testTheFitFractionIsAMetricThatACallerCanChange() {
    let wide = NotebookSession(document: Document(pageCount: 3), metrics: LayoutMetrics(fitWidthFraction: 1), viewport: portrait)
    XCTAssertEqual(wide.movement.limits.fitZoom, 834.0 / 612.0, accuracy: 1e-12)
    XCTAssertEqual(PageFit.zoom(viewportWidth: 0, contentWidth: 612), 1)
    XCTAssertEqual(PageFit.zoom(viewportWidth: 834, contentWidth: 0), 1)
  }

  func testBeforeAndAfterNumbers() {
    // The numbers the plan quotes: page width in view points on an 834 pt wide iPad in portrait.
    let before = 834.0 // fit = viewport / page width: the page filled the screen
    let after = firstPageOnScreen(portrait).width
    XCTAssertEqual(before, 834)
    XCTAssertEqual(after, 542.1, accuracy: 0.05)
    XCTAssertEqual(before / after, 1 / 0.65, accuracy: 1e-9)
  }
}
