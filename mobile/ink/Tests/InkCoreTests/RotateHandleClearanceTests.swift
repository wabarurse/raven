import XCTest
@testable import InkCore

/// The rotate handle stays out of the strip the app's toolbar covers (on an iPhone a selection near the top of the screen had a handle
/// under the toolbar that nothing could touch): it moves to the bottom edge when the top side lands in the strip.
final class RotateHandleClearanceTests: XCTestCase {
  // A 402 x 874 phone, zoom 0.6756: a box with its top at y = 40 points.
  private let camera = Camera(centre: Vec2(297.5, 437 / 0.6756), zoom: 0.6756, viewport: Vec2(402, 874))

  private func geometry(top: Double, clearance: Double) -> SelectionGeometry {
    SelectionGeometry(base: Rect(x: 100, y: top / 0.6756 + camera.centre.y - 437 / 0.6756, width: 200, height: 100), pageOrigin: .zero, topClearance: clearance)
  }

  func testWithoutAClearanceTheHandleIsAboveTheTopEdge() {
    let g = geometry(top: 40, clearance: 0)
    let stem = g.rotateStem(camera)
    let corners = g.viewCorners(camera)
    XCTAssertEqual(stem.from.y, corners[0].y, accuracy: 1e-9)
    XCTAssertEqual(stem.to.y, corners[0].y - SelectionGeometry.rotateOffset, accuracy: 1e-9)
  }

  func testAHandleThatWouldLandUnderTheToolbarGoesUnderTheBox() {
    let g = geometry(top: 40, clearance: 96)
    let corners = g.viewCorners(camera)
    let stem = g.rotateStem(camera)
    XCTAssertEqual(stem.from.y, corners[2].y, accuracy: 1e-9, "the stem starts at the bottom edge")
    XCTAssertEqual(stem.to.y, corners[2].y + SelectionGeometry.rotateOffset, accuracy: 1e-9)
    XCTAssertEqual(g.rotateHandle(camera), stem.to)
    XCTAssertEqual(g.hit(stem.to, camera: camera), .rotate, "and that handle is the one a touch grabs")
    XCTAssertNotEqual(g.hit(Vec2((corners[0].x + corners[1].x) / 2, corners[0].y - 36), camera: camera), .rotate, "nothing is grabbed under the toolbar")
  }

  func testAHandleWellBelowTheStripStaysOnTop() {
    let g = geometry(top: 200, clearance: 96)
    XCTAssertEqual(g.rotateStem(camera).from.y, g.viewCorners(camera)[0].y, accuracy: 1e-9)
  }

  func testTheHandleFollowsTheBoxUnderRotationToo() {
    // Turned half a revolution, the box's "top" edge is at the bottom of the screen: the usual handle is below it, in the clear.
    var g = geometry(top: 40, clearance: 96)
    g.transform = .rotation(.pi, about: g.base.mid)
    let stem = g.rotateStem(camera)
    XCTAssertGreaterThan(stem.to.y, 96, "in the clear")
  }
}
