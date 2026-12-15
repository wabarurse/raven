import XCTest
@testable import InkCore

final class CameraTests: XCTestCase {
  let viewport = Vec2(834, 1194)

  func testViewAndNotebookPointsRoundTrip() {
    let cam = Camera(centre: Vec2(300, 900), zoom: 2.3, viewport: viewport)
    let p = Vec2(123.4, 777.7)
    let back = cam.notebookPoint(fromView: cam.viewPoint(fromNotebook: p))
    XCTAssertEqual(back.x, p.x, accuracy: 1e-9)
    XCTAssertEqual(back.y, p.y, accuracy: 1e-9)
    // The centre sits in the middle of the screen.
    let mid = cam.viewPoint(fromNotebook: cam.centre)
    XCTAssertEqual(mid.x, 417, accuracy: 1e-9)
    XCTAssertEqual(mid.y, 597, accuracy: 1e-9)
  }

  func testZoomAboutAPointKeepsThatPointFixed() {
    let cam = Camera(centre: Vec2(300, 900), zoom: 1.4, viewport: viewport)
    for anchor in [Vec2(0, 0), Vec2(417, 597), Vec2(800, 100), Vec2(20, 1100)] {
      for z in [0.5, 1.4, 3.0, 8.0] {
        let before = cam.notebookPoint(fromView: anchor)
        let zoomed = cam.zoomed(to: z, about: anchor)
        XCTAssertEqual(zoomed.zoom, z)
        let after = zoomed.notebookPoint(fromView: anchor)
        XCTAssertEqual(after.x, before.x, accuracy: 1e-9)
        XCTAssertEqual(after.y, before.y, accuracy: 1e-9)
      }
    }
  }

  func testVisibleRect() {
    let cam = Camera(centre: Vec2(300, 900), zoom: 2, viewport: viewport)
    let r = cam.visibleRect
    XCTAssertEqual(r.width, 417, accuracy: 1e-9)
    XCTAssertEqual(r.height, 597, accuracy: 1e-9)
    XCTAssertEqual(r.mid.x, 300, accuracy: 1e-9)
    XCTAssertEqual(r.mid.y, 900, accuracy: 1e-9)
  }

  func testNotebookPointDoesNotDependOnPageUnitsBeingBaked() {
    // The coordinate rule: the same page point maps to the screen at any zoom, and back.
    let page = Vec2(100, 200)
    for z in [0.4, 1, 5] {
      let cam = Camera(centre: page, zoom: z, viewport: viewport)
      XCTAssertEqual(cam.viewPoint(fromNotebook: page), viewport / 2)
    }
  }
}

final class LimitsTests: XCTestCase {
  let viewport = Vec2(834, 1194)
  lazy var layout = NotebookLayout(pages: (0..<5).map { _ in Page() })
  lazy var limits = CameraLimits(layout: layout, viewport: viewport)

  func testFitZoomIsTheFractionOfTheWidthRavenhUses() {
    // The fit page is 0.65 of the viewport's width (ravenh's PageFit), side margins either side.
    XCTAssertEqual(limits.fitZoom, 834.0 * 0.65 / 612.0, accuracy: 1e-12)
    XCTAssertEqual(limits.fitZoom * 612, 834 * 0.65, accuracy: 1e-9)
    XCTAssertEqual(limits.minZoom, limits.fitZoom)
    // The maximum is absolute: step 1's 6 x an edge-to-edge A4 page (834 / 595 x 6 pt per unit).
    XCTAssertEqual(limits.maxZoom, 834.0 / 595.0 * 6, accuracy: 1e-12)
  }

  func testOpeningCameraIsFitAtTheTopCentred() {
    let c = limits.openingCamera
    XCTAssertEqual(c.zoom, limits.fitZoom, accuracy: 1e-12)
    XCTAssertEqual(c.centre.x, 306, accuracy: 1e-9)
    XCTAssertEqual(c.visibleRect.minY, 0, accuracy: 1e-9)
    XCTAssertTrue(limits.isAtRest(c))
  }

  func testBottomCameraTouchesTheEnd() {
    let c = limits.bottomCamera
    XCTAssertEqual(c.visibleRect.maxY, layout.content.maxY, accuracy: 1e-9)
  }

  func testNarrowerThanTheScreenCollapsesToTheMiddle() {
    // Below the fit the page is narrower than the screen: the x range is the page's middle only.
    let z = limits.fitZoom * 0.6
    let r = limits.centreRange(axis: 0, zoom: z)
    XCTAssertTrue(r.isPoint)
    XCTAssertEqual(r.lower, 306, accuracy: 1e-9)
    // At the fit it is (within rounding) a point too.
    XCTAssertEqual(limits.centreRange(axis: 0, zoom: limits.fitZoom).lower, 306, accuracy: 1e-6)
    // Zoomed in it is a real range.
    XCTAssertFalse(limits.centreRange(axis: 0, zoom: limits.fitZoom * 2).isPoint)
  }

  func testShortContentCollapsesVerticallyToo() {
    let short = CameraLimits(layout: NotebookLayout(pages: [Page()]), viewport: Vec2(390, 2000))
    XCTAssertTrue(short.centreRange(axis: 1, zoom: short.fitZoom).isPoint)
  }

  func testClampSpringBackTargets() {
    let off = Camera(centre: Vec2(-900, 99999), zoom: 0.01, viewport: viewport)
    let c = limits.clamp(off)
    XCTAssertEqual(c.zoom, limits.minZoom)
    XCTAssertEqual(c.centre.x, 306, accuracy: 1e-9)
    XCTAssertEqual(c.visibleRect.maxY, layout.content.maxY, accuracy: 1e-9)
    let high = limits.clamp(Camera(centre: Vec2(0, 0), zoom: 100, viewport: viewport))
    XCTAssertEqual(high.zoom, limits.maxZoom)
    XCTAssertEqual(high.visibleRect.minX, 0, accuracy: 1e-9)
    XCTAssertEqual(high.visibleRect.minY, 0, accuracy: 1e-9)
  }

  func testEdgesNeverShowMoreThanTheContentWhenZoomedIn() {
    let z = limits.fitZoom * 3
    let r = limits.centreRanges(zoom: z)
    let left = Camera(centre: Vec2(r.x.lower, r.y.lower), zoom: z, viewport: viewport).visibleRect
    XCTAssertEqual(left.minX, 0, accuracy: 1e-9)
    XCTAssertEqual(left.minY, 0, accuracy: 1e-9)
    let right = Camera(centre: Vec2(r.x.upper, r.y.upper), zoom: z, viewport: viewport).visibleRect
    XCTAssertEqual(right.maxX, 612, accuracy: 1e-9)
    XCTAssertEqual(right.maxY, layout.content.maxY, accuracy: 1e-9)
  }
}
