import PencilKit
import UIKit
import XCTest
@testable import ravenh

/// The overlay eraser (whole-stroke / filtered) on the real `HnotePageView`
/// path: strokes go as the tip reaches them, and the tip is a size on the page.
@MainActor
final class EraserOverlayTests: XCTestCase {
  private var host: UIView {
    let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    return window ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 1194))
  }

  private func makePage(_ id: String, size: EraserSize = .small) -> HnotePageView {
    let page = HnotePageView(pageId: id)
    page.frame = CGRect(x: 0, y: 0, width: 320, height: 414)
    host.addSubview(page)
    addTeardownBlock { page.removeFromSuperview() }
    page.layoutIfNeeded()
    page.setTool("eraser")
    page.setEraser(EraserConfig(mode: .stroke, size: size))
    return page
  }

  /// Owner, 2026-12-09: with several strokes under one sweep, the strokes
  /// stayed on the page until the Pencil lifted. Each must leave
  /// `canvasView.drawing` on the display-link tick after the tip reaches it,
  /// even though PencilKit never reports a finished render in between.
  func testASweepRemovesEachStrokeBeforeTheLiftWithoutTheRenderCallback() {
    let page = makePage("sweep")
    let xs: [CGFloat] = [60, 140, 220]
    for x in xs { page.appendTestStroke(points: [CGPoint(x: x, y: 100), CGPoint(x: x, y: 200)]) }
    XCTAssertEqual(page.strokeCount, 3)
    page.simulateGesture(.eraser, state: .began, at: CGPoint(x: 10, y: 150))
    var x: CGFloat = 10
    while x < 300 {
      x += 10
      page.simulateGesture(.eraser, state: .changed, at: CGPoint(x: x, y: 150))
      page.tickTestErase()
      let reached = xs.filter { $0 <= x - page.eraserRadiusForTest }.count
      XCTAssertLessThanOrEqual(page.strokeCount, 3 - reached, "at x \(x) every stroke the tip has passed is gone before the lift")
    }
    XCTAssertEqual(page.strokeCount, 0, "all three gone mid-gesture")
    XCTAssertTrue(page.isInkingInProgress, "the gesture has not ended")
    page.simulateGesture(.eraser, state: .ended, at: CGPoint(x: x, y: 150))
    XCTAssertEqual(page.strokeCount, 0)
    XCTAssertFalse(page.isInkingInProgress)
    page.performUndo()
    XCTAssertEqual(page.strokeCount, 3, "the sweep is one undo step")
  }

  /// EraserSize is a width on the page: at every zoom the overlay erases within
  /// width / 2 PAGE points (plain, no zoom factor: the canvas is in page
  /// coordinates), and the ring is drawn at that size × the zoom on screen.
  func testTheEraserIsAPageSizeAtEveryBakedZoom() {
    let size = EraserSize.small
    var pageRadii: [CGFloat] = []
    for scale: CGFloat in [0.5, 1, 3] {
      let page = makePage("radius-\(scale)", size: size)
      page.setDisplayScale(scale)
      pageRadii.append(page.eraserRadiusForTest)
      XCTAssertEqual(page.eraserRadiusForTest, size.width / 2, accuracy: 0.001, "page radius at \(scale)×")
      XCTAssertEqual(page.eraserViewRadiusForTest, size.width / 2 * scale, accuracy: 0.001, "ring radius at \(scale)×")
      // A vertical stroke at page x 100; touches 14 page points away miss it, 5 away hit it.
      page.appendTestStroke(points: [CGPoint(x: 100, y: 40), CGPoint(x: 100, y: 120)])
      func touch(pageX: CGFloat) {
        let p = CGPoint(x: pageX * scale, y: 80 * scale)
        page.simulateGesture(.eraser, state: .began, at: p)
        XCTAssertEqual(page.eraserRingDiameter / scale, size.width, accuracy: 0.01, "the ring is the erasing size × the zoom at \(scale)×")
        page.simulateGesture(.eraser, state: .ended, at: p)
      }
      touch(pageX: 100 - 14)
      XCTAssertEqual(page.strokeCount, 1, "14 page points away is outside the tip at \(scale)×")
      touch(pageX: 100 - 5)
      XCTAssertEqual(page.strokeCount, 0, "5 page points away is inside the tip at \(scale)×")
    }
    XCTAssertEqual(Set(pageRadii).count, 1, "the eraser's page radius is the same at three zooms: \(pageRadii)")
  }
}

extension EraserOverlayTests {
  /// The partial eraser is PencilKit's bitmap eraser at the page width × the
  /// zoom (PencilKit measures its width in screen points,
  /// `HnotePageView.partialEraserWidthIsScreen`; clamped to its range), and the
  /// ring and the tap erase use that same size: a page size at every zoom (where
  /// the range allows), a ring of the page width × the zoom.
  func testThePartialEraserIsAPageSizeAtEveryBakedZoom() {
    let range = PKEraserTool.EraserType.fixedWidthBitmap.validWidthRange
    for scale: CGFloat in [0.5, 1, 3] {
      let page = makePage("partial-\(scale)", size: .medium)
      page.setEraser(EraserConfig(mode: .partial, size: .medium))
      page.setDisplayScale(scale)
      let tool = min(max(EraserSize.medium.width * scale, range.lowerBound), range.upperBound)
      let expected = tool / scale
      XCTAssertEqual(page.pencilKitEraserWidthForTest ?? -1, tool, accuracy: 0.01, "PencilKit width at \(scale)×")
      XCTAssertEqual(page.eraserRadiusForTest * 2, expected, accuracy: 0.01, "tap radius (page) at \(scale)×")
      XCTAssertEqual(page.eraserViewRadiusForTest * 2, expected * scale, accuracy: 0.01, "ring at \(scale)×")
    }
  }
}
