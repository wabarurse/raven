import PencilKit
import UIKit
import XCTest
@testable import ravenh

/// The page's `PKCanvasView` owns the zoom (`HnotePageView.setViewport`): the
/// drawing is in page coordinates for good, so PencilKit records a stroke at the
/// same page width at any zoom (plan `2026-12-09-ravenh-pencilkit-zoom.md`). What
/// PencilKit RECORDS for a real touch is asserted in the UI tests (a synthetic
/// finger line at two zooms, `EraserMatrixTests.testRecordedPenWidth…`); here,
/// everything around it: no re-set on a zoom change, the window slide as a
/// contentOffset, and touches crossing into page coordinates.
@MainActor
final class PencilKitZoomTests: XCTestCase {
  private var host: UIView {
    let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    return window ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 1194))
  }

  private func makePage(_ id: String) -> HnotePageView {
    let page = HnotePageView(pageId: id)
    page.frame = CGRect(x: 0, y: 0, width: 320, height: 414)
    host.addSubview(page)
    addTeardownBlock { page.removeFromSuperview() }
    page.layoutIfNeeded()
    return page
  }

  func testAZoomChangeNeverReSetsTheDrawing() throws {
    let page = makePage("no-reset")
    page.appendTestStroke(points: [CGPoint(x: 40, y: 40), CGPoint(x: 200, y: 40)])
    page.appendTestStroke(points: [CGPoint(x: 40, y: 90), CGPoint(x: 200, y: 90)])
    let reloads = page.drawingReloadCount
    let extent = try XCTUnwrap(page.contentExtentNatural)
    for scale: CGFloat in [2, 0.5, 3, 1] {
      page.setDisplayScale(scale)
      XCTAssertEqual(page.canvasZoomScale, scale, accuracy: 0.001, "the canvas's own zoom is the page's zoom (\(scale)×)")
      XCTAssertEqual(page.drawingReloadCount, reloads, "zooming to \(scale)× re-set the drawing")
      let now = try XCTUnwrap(page.contentExtentNatural)
      XCTAssertEqual(now.minX, extent.minX, accuracy: 0.001, "the drawing stays in page coordinates at \(scale)×")
      XCTAssertEqual(now.width, extent.width, accuracy: 0.001)
      XCTAssertEqual(page.strokeCount, 2)
    }
  }

  /// The recorded size of a stroke, read in page points, does not depend on the
  /// zoom the page is at (the stroke is written in page points).
  func testAStrokeIsMeasuredInPagePointsAtEveryZoom() throws {
    var widths: [CGFloat] = []
    for scale: CGFloat in [0.5, 1, 3] {
      let page = makePage("ink-\(scale)")
      page.setDisplayScale(scale)
      page.appendTestStroke(points: [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 20)])
      widths.append(try XCTUnwrap(page.lastInkWidth))
    }
    XCTAssertEqual(widths, [4, 4, 4], "median point size in page units at three zooms")
  }

  func testUndoAcrossAZoomRestoresPageCoordinates() throws {
    let page = makePage("undo-zoom")
    page.appendTestStroke(points: [CGPoint(x: 40, y: 40), CGPoint(x: 200, y: 40)])
    let extent = try XCTUnwrap(page.contentExtentNatural)
    page.appendTestStroke(points: [CGPoint(x: 40, y: 90), CGPoint(x: 200, y: 90)])
    page.setDisplayScale(3)
    page.performUndo()
    XCTAssertEqual(page.strokeCount, 1)
    XCTAssertEqual(try XCTUnwrap(page.contentExtentNatural).maxY, extent.maxY, accuracy: 0.001, "no conversion: undo puts back page coordinates")
    page.performRedo()
    XCTAssertEqual(page.strokeCount, 2)
  }

  /// An infinite canvas's window slide is a contentOffset change of the canvas:
  /// origin × zoom, with the drawing (canvas-space) untouched.
  func testTheInfiniteWindowSlideIsAContentOffsetChange() throws {
    let page = makePage("slide")
    page.setLayoutMode("infinite")
    page.appendTestStroke(points: [CGPoint(x: -100, y: 20), CGPoint(x: 100, y: 20)])
    let reloads = page.drawingReloadCount
    let extent = try XCTUnwrap(page.contentExtentNatural)
    for (origin, scale) in [(CGPoint(x: -150, y: -75), CGFloat(2)), (CGPoint(x: 100, y: 50), 2), (CGPoint(x: -20, y: 30), 0.5)] {
      page.setViewport(origin: origin, displayScale: scale)
      XCTAssertEqual(page.canvasContentOffset.x, origin.x * scale, accuracy: 0.5, "offset x at origin \(origin), \(scale)×")
      XCTAssertEqual(page.canvasContentOffset.y, origin.y * scale, accuracy: 0.5, "offset y at origin \(origin), \(scale)×")
      XCTAssertEqual(page.drawingReloadCount, reloads, "sliding the window re-set the drawing")
      XCTAssertEqual(try XCTUnwrap(page.contentExtentNatural).minX, extent.minX, accuracy: 0.001)
    }
  }

  /// A lasso loop is drawn on screen (this view's coordinates); it selects the
  /// stroke that is there on the page at the current zoom.
  func testTheLassoSelectsInPageCoordinatesAtAZoom() throws {
    let page = makePage("lasso-zoom")
    page.appendTestStroke(points: [CGPoint(x: 50, y: 50), CGPoint(x: 150, y: 50)])
    page.appendTestStroke(points: [CGPoint(x: 50, y: 150), CGPoint(x: 150, y: 150)])
    page.setDisplayScale(2)
    page.setTool("lasso")
    // Around the first stroke only: it is at view x 100…300, y 100 at 2×.
    page.simulateGesture(.lasso, state: .began, at: CGPoint(x: 80, y: 70))
    for p in [CGPoint(x: 320, y: 70), CGPoint(x: 320, y: 130), CGPoint(x: 80, y: 130)] {
      page.simulateGesture(.lasso, state: .changed, at: p)
    }
    page.simulateGesture(.lasso, state: .ended, at: CGPoint(x: 80, y: 130))
    XCTAssertEqual(page.selectedStrokeCountForTest, 1, "the loop around view y 100 takes the stroke at page y 50")
    let box = try XCTUnwrap(page.selectionBoxFrameForTest)
    XCTAssertEqual(box.midX, 200, accuracy: 4, "the selection box is on the stroke as it shows on screen")
    XCTAssertEqual(box.midY, 100, accuracy: 20)
  }

  /// A whole-stroke erase tap takes the same page area at three zooms.
  func testTheEraserTakesTheSamePageAreaAtThreeZooms() {
    for scale: CGFloat in [0.5, 1, 3] {
      let page = makePage("erase-\(scale)")
      page.setDisplayScale(scale)
      page.setTool("eraser")
      page.setEraser(EraserConfig(mode: .stroke, size: .medium))
      page.appendTestStroke(points: [CGPoint(x: 100, y: 40), CGPoint(x: 100, y: 120)])
      // The medium tip is 28 page points across: 20 page points away misses, 8 away hits.
      page.simulateGesture(.eraser, state: .began, at: CGPoint(x: (100 - 20) * scale, y: 80 * scale))
      page.simulateGesture(.eraser, state: .ended, at: CGPoint(x: (100 - 20) * scale, y: 80 * scale))
      XCTAssertEqual(page.strokeCount, 1, "20 page points away is outside the tip at \(scale)×")
      page.simulateGesture(.eraser, state: .began, at: CGPoint(x: (100 - 8) * scale, y: 80 * scale))
      page.simulateGesture(.eraser, state: .ended, at: CGPoint(x: (100 - 8) * scale, y: 80 * scale))
      XCTAssertEqual(page.strokeCount, 0, "8 page points away is inside the tip at \(scale)×")
    }
  }
}
