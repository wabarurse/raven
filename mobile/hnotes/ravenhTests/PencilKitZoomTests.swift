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

  override func setUp() {
    super.setUp()
    HnotePageView.reanchorSettleSeconds = 0
  }

  override func tearDown() {
    HnotePageView.reanchorSettleSeconds = 0.3
    super.tearDown()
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

  /// What the code under test produces, not a constant: the page-to-canvas
  /// conversions, the canvas's zoomScale and the stored coordinates agree at three
  /// zooms and after a window slide. (What PencilKit RECORDS for a real touch — the
  /// stroke's page width at two and three zooms — is asserted by the UI test
  /// `EraserMatrixTests.testRecordedPenWidthIsPageFixed…` through the readout.)
  func testTheConversionsAgreeAtThreeZoomsAndAfterAWindowSlide() throws {
    let natural = [CGPoint(x: 20, y: 30), CGPoint(x: 80, y: 30)]
    for infinite in [false, true] {
      for scale: CGFloat in [0.5, 1, 3] {
        let page = makePage("conv-\(infinite)-\(scale)")
        if infinite { page.setLayoutMode("infinite") }
        page.setDisplayScale(scale)
        page.appendTestStroke(points: natural)
        XCTAssertEqual(page.canvasZoomScale, scale, accuracy: 0.001)
        for origin in infinite ? [CGPoint.zero, CGPoint(x: -700, y: 250)] : [CGPoint.zero] {
          page.setViewport(origin: origin, displayScale: scale)
          let content = try XCTUnwrap(page.canvasContentDrawing.strokes.first?.firstPoint)
          let base = try XCTUnwrap(page.canvasBaseDrawing.strokes.first?.firstPoint)
          XCTAssertEqual(base.x, natural[0].x, accuracy: 0.001, "the stored coordinates are the natural ones (infinite \(infinite), \(scale)×, origin \(origin))")
          XCTAssertEqual(base.y, natural[0].y, accuracy: 0.001)
          XCTAssertEqual(content.x - base.x, page.canvasAnchor.x, accuracy: 0.001, "content = base + anchor")
          let view = page.pagePoint(fromContent: content)
          XCTAssertEqual(view.x, (natural[0].x - origin.x) * scale, accuracy: 0.01, "the stroke shows where the page view says it is")
          XCTAssertEqual(view.y, (natural[0].y - origin.y) * scale, accuracy: 0.01)
          let back = page.contentPoint(fromPage: view)
          XCTAssertEqual(back.x, content.x, accuracy: 0.01, "page → content → page round-trips")
          XCTAssertEqual(back.y, content.y, accuracy: 0.01)
          let want = CGPoint(x: (origin.x + page.canvasAnchor.x) * scale, y: (origin.y + page.canvasAnchor.y) * scale)
          XCTAssertEqual(page.canvasContentOffset.x, want.x, accuracy: 0.5, "contentOffset = (origin + anchor) × zoom")
          XCTAssertEqual(page.canvasContentOffset.y, want.y, accuracy: 0.5)
          XCTAssertEqual(page.canvasZoomScale, scale, accuracy: 0.001)
        }
      }
    }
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
  /// (origin + anchor) × zoom, with the drawing untouched (no re-set while the
  /// window stays inside the anchor's range).
  func testTheInfiniteWindowSlideIsAContentOffsetChange() throws {
    let page = makePage("slide")
    page.setLayoutMode("infinite")
    page.appendTestStroke(points: [CGPoint(x: -100, y: 20), CGPoint(x: 100, y: 20)])
    let reloads = page.drawingReloadCount
    let extent = try XCTUnwrap(page.contentExtentNatural)
    for (origin, scale) in [(CGPoint(x: -150, y: -75), CGFloat(2)), (CGPoint(x: 100, y: 50), 2), (CGPoint(x: -20, y: 30), 0.5)] {
      page.setViewport(origin: origin, displayScale: scale)
      XCTAssertEqual(page.canvasContentOffset.x, (origin.x + page.canvasAnchor.x) * scale, accuracy: 0.5, "offset x at origin \(origin), \(scale)×")
      XCTAssertEqual(page.canvasContentOffset.y, (origin.y + page.canvasAnchor.y) * scale, accuracy: 0.5, "offset y at origin \(origin), \(scale)×")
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

  // MARK: Infinite canvas: ink at negative canvas coordinates (the anchor)

  /// PencilKit's content starts at (0, 0): the canvas holds the drawing translated
  /// by the anchor, while everything stored, exported and read back stays in the
  /// canvas-space (base) coordinates, negative ones included.
  private func baseStrokes(at page: HnotePageView) -> [PKStroke] { page.canvasBaseDrawing.strokes }

  private func line(_ a: CGPoint, _ b: CGPoint) -> PKStroke {
    let points = [a, b].enumerated().map { i, p in
      PKStrokePoint(location: p, timeOffset: Double(i) * 0.1, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
    }
    return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 1_700_000_000)))
  }

  /// Wholly negative, crossing x = 0, crossing y = 0 and positive.
  private var negativeFixture: PKDrawing {
    PKDrawing(strokes: [
      line(CGPoint(x: -150, y: -120), CGPoint(x: -30, y: -120)),
      line(CGPoint(x: -40, y: 20), CGPoint(x: 40, y: 20)),
      line(CGPoint(x: 20, y: -30), CGPoint(x: 20, y: 50)),
      line(CGPoint(x: 60, y: 60), CGPoint(x: 140, y: 60)),
    ])
  }

  private func makeInfinitePage(_ id: String, origin: CGPoint = CGPoint(x: -200, y: -150), scale: CGFloat = 1) -> HnotePageView {
    let page = makePage(id)
    page.setLayoutMode("infinite")
    page.setViewport(origin: origin, displayScale: scale)
    return page
  }

  func testStrokesAtNegativeCoordinatesAreKeptInBaseCoordinates() throws {
    let page = makeInfinitePage("negative-append")
    page.appendTestStroke(points: [CGPoint(x: -150, y: -120), CGPoint(x: -30, y: -120)])
    page.appendTestStroke(points: [CGPoint(x: -60, y: 40), CGPoint(x: 60, y: 40)])
    page.appendTestStroke(points: [CGPoint(x: 60, y: -60), CGPoint(x: 60, y: 60)])
    page.appendTestStroke(points: [CGPoint(x: 30, y: 100), CGPoint(x: 150, y: 100)])
    XCTAssertEqual(page.strokeCount, 4)
    XCTAssertGreaterThan(page.canvasAnchor.x, 0)
    for stroke in page.canvasContentDrawing.strokes {
      XCTAssertGreaterThan(stroke.renderBounds.minX, 0, "every stroke is inside PencilKit's positive content area")
      XCTAssertGreaterThan(stroke.renderBounds.minY, 0)
    }
    let base = baseStrokes(at: page)
    XCTAssertEqual(base[0].firstPoint?.x ?? 0, -150, accuracy: 0.001, "a stroke wholly at negative coordinates is stored where it was drawn")
    XCTAssertEqual(base[0].firstPoint?.y ?? 0, -120, accuracy: 0.001)
    XCTAssertEqual(base[1].firstPoint?.x ?? 0, -60, accuracy: 0.001, "a stroke crossing x = 0 is kept whole")
    XCTAssertEqual(base[2].firstPoint?.y ?? 0, -60, accuracy: 0.001, "a stroke crossing y = 0 is kept whole")
    let widths = base.map { StrokeLog.measure($0).widths.median }
    XCTAssertEqual(widths, [4, 4, 4, 4], "the same page width as the positive one (a translation never changes a width)")
    let extent = try XCTUnwrap(page.contentExtentNatural)
    XCTAssertLessThan(extent.minX, -140)
    XCTAssertLessThan(extent.minY, -115)
  }

  /// A notebook saved before the anchor (6bec2b2f drew negative ink at negative
  /// coordinates) loads and renders, can be erased and lassoed, and saves back
  /// the same base coordinates when untouched.
  func testANotebookWithNegativeInkLoadsErasesLassosAndSavesBackUnchanged() throws {
    let fixture = negativeFixture
    let page = makeInfinitePage("negative-fixture")
    page.loadBaseDrawingForTest(fixture)
    XCTAssertEqual(page.strokeCount, 4)
    for stroke in page.canvasContentDrawing.strokes {
      XCTAssertGreaterThan(stroke.renderBounds.minX, 0, "every stroke of the loaded notebook is drawn in positive content space")
      XCTAssertGreaterThan(stroke.renderBounds.minY, 0)
    }
    // Untouched: the save writes the loaded coordinates back, stroke for stroke.
    let saved = try PKDrawing(data: page.canvasBaseDrawing.dataRepresentation())
    XCTAssertEqual(saved.strokes.count, 4)
    for (a, b) in zip(saved.strokes, fixture.strokes) {
      XCTAssertEqual(a.transform, b.transform, "the anchor translation left no trace in the stored stroke")
      XCTAssertEqual(a.path.map(\.location), b.path.map(\.location))
      XCTAssertEqual(a.path.map(\.size), b.path.map(\.size))
    }
    // Erase the wholly negative line (view (50…170, 30) at origin (−200, −150)).
    page.setTool("eraser")
    page.setEraser(EraserConfig(mode: .stroke, size: .medium))
    page.simulateGesture(.eraser, state: .began, at: CGPoint(x: 110, y: 30))
    page.simulateGesture(.eraser, state: .ended, at: CGPoint(x: 110, y: 30))
    XCTAssertEqual(page.strokeCount, 3, "ink at negative coordinates can be erased")
    page.performUndo()
    XCTAssertEqual(page.strokeCount, 4)
    XCTAssertEqual(page.canvasBaseDrawing.strokes.first?.firstPoint?.x ?? 0, -150, accuracy: 0.001, "undo restores base coordinates")
    // Lasso the crossing line (view (160…240, 170)).
    page.setTool("lasso")
    page.simulateGesture(.lasso, state: .began, at: CGPoint(x: 140, y: 150))
    for p in [CGPoint(x: 260, y: 150), CGPoint(x: 260, y: 190), CGPoint(x: 140, y: 190)] {
      page.simulateGesture(.lasso, state: .changed, at: p)
    }
    page.simulateGesture(.lasso, state: .ended, at: CGPoint(x: 140, y: 190))
    XCTAssertEqual(page.selectedStrokeCountForTest, 1, "ink crossing x = 0 can be lassoed")
    let box = try XCTUnwrap(page.selectionBoxFrameForTest)
    XCTAssertEqual(box.midX, 200, accuracy: 4)
  }

  /// A re-anchor is a drawing re-set: it never happens while a stroke is down; it
  /// lands when the stroke ends, and a window slide inside the anchor's range is
  /// only a contentOffset change.
  func testAReanchorWaitsForTheEndOfAStroke() throws {
    let page = makeInfinitePage("reanchor-stroke", origin: .zero)
    page.appendTestStroke(points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100)])
    let anchor = page.canvasAnchor
    let reloads = page.drawingReloadCount
    let count = page.reanchorCount
    page.setViewport(origin: CGPoint(x: -4000, y: 500), displayScale: 1)
    XCTAssertEqual(page.canvasAnchor, anchor, "a slide inside the range moves only the contentOffset")
    XCTAssertEqual(page.drawingReloadCount, reloads)
    XCTAssertEqual(page.reanchorCount, count)
    page.beginTestStroke()
    page.setViewport(origin: CGPoint(x: -13_000, y: 500), displayScale: 1)
    XCTAssertEqual(page.canvasAnchor, anchor, "no re-anchor mid-stroke")
    XCTAssertEqual(page.drawingReloadCount, reloads, "no drawing re-set mid-stroke")
    page.endTestStroke()
    XCTAssertNotEqual(page.canvasAnchor, anchor, "the re-anchor lands when the stroke ends")
    XCTAssertEqual(page.reanchorCount, count + 1, "exactly one drawing re-set")
    XCTAssertEqual(page.drawingReloadCount, reloads + 1)
    XCTAssertEqual(baseStrokes(at: page).first?.firstPoint?.x ?? 0, 100, accuracy: 0.001, "stored coordinates unchanged by a re-anchor")
    XCTAssertGreaterThan(page.canvasContentDrawing.bounds.minX, 0)
  }

  /// An undo snapshot taken before a re-anchor restores correctly after it.
  func testUndoAcrossAReanchor() throws {
    let page = makeInfinitePage("reanchor-undo", origin: .zero)
    page.appendTestStroke(points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100)])
    page.appendTestStroke(points: [CGPoint(x: 100, y: 200), CGPoint(x: 200, y: 200)])
    let before = page.canvasAnchor
    page.setViewport(origin: CGPoint(x: -13_000, y: 0), displayScale: 1)
    XCTAssertNotEqual(page.canvasAnchor, before, "the window moved far enough to re-anchor")
    page.performUndo()
    XCTAssertEqual(page.strokeCount, 1)
    XCTAssertEqual(baseStrokes(at: page).first?.firstPoint?.y ?? 0, 100, accuracy: 0.001, "undo puts back base coordinates under the new anchor")
    XCTAssertGreaterThan(page.canvasContentDrawing.bounds.minX, 0)
    page.performRedo()
    XCTAssertEqual(page.strokeCount, 2)
    XCTAssertEqual(baseStrokes(at: page).last?.firstPoint?.y ?? 0, 200, accuracy: 0.001)
  }

  /// A paged notebook is unaffected: anchor zero, never a re-set.
  func testAPagedPageNeverReanchors() {
    let page = makePage("paged-anchor")
    page.appendTestStroke(points: [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 20)])
    let reloads = page.drawingReloadCount
    for scale: CGFloat in [2, 0.5, 3] { page.setDisplayScale(scale) }
    XCTAssertEqual(page.canvasAnchor, .zero)
    XCTAssertEqual(page.reanchorCount, 0)
    XCTAssertEqual(page.drawingReloadCount, reloads)
  }
}

private extension PKStroke {
  /// The first point where the stroke is drawn: its path location through the
  /// stroke's own transform. A translation of a whole drawing (`transformed(using:)`,
  /// so the anchor) lands in `transform`, never in the path.
  var firstPoint: CGPoint? { path.first.map { $0.location.applying(transform) } }
}

extension PencilKitZoomTests {
  // MARK: A re-anchor: covered, at rest, never inside a gesture

  private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !condition(), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    return condition()
  }

  /// The ground view's cover goes up BEFORE the drawing is re-set, and only once the
  /// notebook is at rest (`reanchorGate`); until then the re-anchor waits.
  func testAReanchorWaitsForRestAndAsksForTheCoverBeforeTheReSet() throws {
    let page = makeInfinitePage("reanchor-cover", origin: .zero)
    page.appendTestStroke(points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100)])
    let anchor = page.canvasAnchor
    let reloads = page.drawingReloadCount
    var atRest = false
    var calls: [(atRest: Bool, reloadsThen: Int)] = []
    var rendersAtWill = 0
    page.reanchorGate = { atRest }
    page.onWillReanchor = { calls.append(($0, page.drawingReloadCount)); rendersAtWill = page.renderFinishCount }
    page.setViewport(origin: CGPoint(x: -13_000, y: 500), displayScale: 1)
    XCTAssertEqual(page.canvasAnchor, anchor, "not at rest: the re-anchor waits")
    XCTAssertTrue(calls.isEmpty)
    XCTAssertFalse(waitUntil(0.4) { page.reanchorCount > 0 }, "still waiting while the notebook is moving")
    atRest = true
    XCTAssertTrue(waitUntil(2) { page.reanchorCount == 1 }, "it lands once the notebook is at rest")
    XCTAssertEqual(calls.count, 1)
    XCTAssertEqual(calls.first?.atRest, true)
    XCTAssertEqual(calls.first?.reloadsThen, reloads, "the cover is asked for BEFORE the drawing is re-set")
    XCTAssertEqual(page.drawingReloadCount, reloads + 1)
    // Pending until PencilKit's render callback, which may already have arrived in the
    // same run-loop slice that saw the re-anchor (the page is in a window).
    XCTAssertTrue(page.isRescaleRenderPending || page.renderFinishCount > rendersAtWill, "the cover waits for PencilKit's render callback")
    let first = try XCTUnwrap(baseStrokes(at: page).first)
    XCTAssertEqual(try XCTUnwrap(first.path.first).location.applying(first.transform).x, 100, accuracy: 0.001, "stored coordinates unchanged")
  }

  /// A long fling can outrun the wait: when the visible canvas would need content
  /// nearer 0 than the urgent margin the re-anchor goes ahead mid-motion, uncovered.
  func testAnUrgentReanchorDoesNotWaitForRest() throws {
    let page = makeInfinitePage("reanchor-urgent", origin: .zero)
    page.appendTestStroke(points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100)])
    let reloads = page.drawingReloadCount
    var calls: [Bool] = []
    page.reanchorGate = { false }
    page.onWillReanchor = { calls.append($0) }
    page.setViewport(origin: CGPoint(x: -20_400, y: 0), displayScale: 1)   // content x ≈ 80
    XCTAssertEqual(page.reanchorCount, 1, "urgent: no waiting for rest")
    XCTAssertEqual(calls, [false], "and no cover for a moving notebook")
    XCTAssertEqual(page.drawingReloadCount, reloads + 1)
  }

  /// A re-anchor never lands inside a lasso drag or resize.
  func testAReanchorWaitsForALassoDragAndResize() throws {
    for resize in [false, true] {
      let page = makeInfinitePage("reanchor-lasso-\(resize)", origin: CGPoint(x: -200, y: -150))
      page.loadBaseDrawingForTest(negativeFixture)
      page.setTool("lasso")
      page.simulateGesture(.lasso, state: .began, at: CGPoint(x: 140, y: 150))
      for p in [CGPoint(x: 260, y: 150), CGPoint(x: 260, y: 190), CGPoint(x: 140, y: 190)] {
        page.simulateGesture(.lasso, state: .changed, at: p)
      }
      page.simulateGesture(.lasso, state: .ended, at: CGPoint(x: 140, y: 190))
      XCTAssertEqual(page.selectedStrokeCountForTest, 1)
      let gesture: HnotePageView.TestGesture = resize ? .selectionResize : .selectionDrag
      let anchor = page.canvasAnchor
      let reloads = page.drawingReloadCount
      page.simulateGesture(gesture, state: .began)
      XCTAssertTrue(page.isInkingInProgress, "a selection \(resize ? "resize" : "drag") counts as an interaction in progress")
      page.setViewport(origin: CGPoint(x: -13_000, y: -150), displayScale: 1)
      XCTAssertEqual(page.canvasAnchor, anchor, "no re-anchor inside a lasso \(resize ? "resize" : "drag")")
      XCTAssertEqual(page.drawingReloadCount, reloads)
      page.simulateGesture(gesture, state: .ended)
      XCTAssertFalse(page.isInkingInProgress)
      XCTAssertTrue(waitUntil(2) { page.reanchorCount == 1 }, "it lands when the gesture is over")
      XCTAssertNotEqual(page.canvasAnchor, anchor)
    }
  }

  /// The real settle (not 0): a re-anchor does not land inside the 0.3 s after a
  /// stroke lifts, so a stroke PencilKit reports late still goes in under the old
  /// anchor and is carried by the re-anchor.
  func testTheRealSettleKeepsALateStroke() throws {
    HnotePageView.reanchorSettleSeconds = 0.3
    let page = makeInfinitePage("reanchor-settle", origin: .zero)
    page.appendTestStroke(points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100)])
    let anchor = page.canvasAnchor
    page.beginTestStroke()
    page.endTestStroke()                                    // the Pencil lifts; the change is not reported yet
    page.setViewport(origin: CGPoint(x: -13_000, y: 500), displayScale: 1)   // far enough to re-anchor
    XCTAssertEqual(page.canvasAnchor, anchor, "inside the settle after a lift the anchor does not move")
    XCTAssertEqual(page.reanchorCount, 0)
    page.appendTestStroke(points: [CGPoint(x: 300, y: 300), CGPoint(x: 400, y: 300)])   // PencilKit's late change
    page.markTestDrawingChanged()
    XCTAssertTrue(waitUntil(3) { page.reanchorCount == 1 }, "the re-anchor lands after the settle")
    XCTAssertEqual(page.strokeCount, 2, "the late stroke was not lost")
    let strokes = baseStrokes(at: page)
    let late = try XCTUnwrap(strokes.last)
    let start = try XCTUnwrap(late.path.first).location.applying(late.transform)
    XCTAssertEqual(start.x, 300, accuracy: 0.001, "and it is in the same base coordinates")
    XCTAssertEqual(start.y, 300, accuracy: 0.001)
  }

  /// A lasso selection made while a re-anchor waits for rest (a Pencil lasso during the
  /// deceleration stops it; the re-anchor then lands 0.3 s after the lasso) survives
  /// the re-anchor: its box is in view coordinates and its indices survive the translation.
  func testASelectionMadeWhileAReanchorWaitsSurvivesIt() throws {
    let page = makeInfinitePage("reanchor-keeps-selection", origin: CGPoint(x: -200, y: -150))
    page.appendTestStroke(points: [CGPoint(x: -40, y: 20), CGPoint(x: 40, y: 20)])
    var atRest = false
    page.reanchorGate = { atRest }
    page.setViewport(origin: CGPoint(x: -13_000, y: -150), displayScale: 1)
    page.appendTestStroke(points: [CGPoint(x: -12_960, y: 20), CGPoint(x: -12_880, y: 20)])
    page.setTool("lasso")
    page.simulateGesture(.lasso, state: .began, at: CGPoint(x: 10, y: 150))
    for p in [CGPoint(x: 160, y: 150), CGPoint(x: 160, y: 190), CGPoint(x: 10, y: 190)] { page.simulateGesture(.lasso, state: .changed, at: p) }
    page.simulateGesture(.lasso, state: .ended, at: CGPoint(x: 10, y: 190))
    XCTAssertEqual(page.selectedStrokeCountForTest, 1)
    XCTAssertEqual(page.reanchorCount, 0, "still waiting for rest")
    atRest = true
    XCTAssertTrue(waitUntil(2) { page.reanchorCount == 1 })
    XCTAssertEqual(page.selectedStrokeCountForTest, 1, "the re-anchor keeps the selection")
    let kept = try XCTUnwrap(baseStrokes(at: page).last)
    XCTAssertEqual(try XCTUnwrap(kept.path.first).location.applying(kept.transform).x, -12_960, accuracy: 0.001)
  }

  /// The zoom-only cover hold: 50 ms faded into half-drawn tiles (about 16 bad
  /// frames per zoom-out at 3000 strokes, measured), 300 ms did not.
  func testTheZoomOnlyCoverHoldIsLongEnoughToHideTheRetile() {
    XCTAssertGreaterThanOrEqual(TwozeroHnoteGroundView.zoomOnlyCoverHold, 0.3)
    XCTAssertLessThan(TwozeroHnoteGroundView.zoomOnlyCoverHold, TwozeroHnoteGroundView.sharpenTimeout / 2)
  }
}
