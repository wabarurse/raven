import XCTest
@testable import InkCore

/// How sharp a screenshot of a selected area is: the screen's own pixels, capped, so the preview is drawn and the PNG made in a moment.
final class ScreenshotPlanTests: XCTestCase {
  func testTheScreensOwnScaleIsUsedWhenItIsNotTooBig() {
    // An iPad at the fit (zoom 1.1) on a 2x screen: 2.2 device pixels a unit.
    XCTAssertEqual(ScreenshotPlan.pixelsPerUnit(areaSize: Vec2(300, 200), zoom: 1.1, screenScale: 2), 2.2, accuracy: 1e-9)
  }

  func testNeverFinerThanThreePixelsAUnitHoweverFarTheViewIsZoomedIn() {
    XCTAssertEqual(ScreenshotPlan.pixelsPerUnit(areaSize: Vec2(100, 100), zoom: 8, screenScale: 3), 3, accuracy: 1e-9)
  }

  func testNeverWiderOrTallerThanTheCapInPixels() {
    let size = Vec2(612, 792)
    let ppu = ScreenshotPlan.pixelsPerUnit(areaSize: size, zoom: 10, screenScale: 2)
    XCTAssertLessThanOrEqual(792 * ppu, ScreenshotPlan.maximumSide + 1e-6)
    XCTAssertLessThan(792 * ppu, 4096, "well under the 4 096 px the first build drew")
    // A thin area keeps the sharpness its length allows.
    XCTAssertEqual(ScreenshotPlan.pixelsPerUnit(areaSize: Vec2(40, 10), zoom: 10, screenScale: 2), 3, accuracy: 1e-9)
  }

  func testAZoomedOutViewStillGetsAUsablePicture() {
    XCTAssertGreaterThanOrEqual(ScreenshotPlan.pixelsPerUnit(areaSize: Vec2(100, 100), zoom: 0.01, screenScale: 2), 0.25)
  }
}
