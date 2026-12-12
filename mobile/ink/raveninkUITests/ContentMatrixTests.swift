import XCTest
import UIKit

/// Ink on the page, under every movement: pages with 3 000 generated strokes each, and on page 1
/// the calibration pattern (bars of known width at known places, `CalibrationContent` in InkCore;
/// the UI tests cannot link it, so the numbers are copied here).
///
/// After each movement the readout's camera predicts where a bar must be on screen; a screenshot
/// of the real pixels then has to agree: the bar's centre within 1 pixel of the prediction and its
/// width, measured as the sum of the antialiasing coverage across it, equal to its width on the page
/// times the zoom. (A one-pixel linear ramp sums to the exact width wherever the edge falls.) If ink
/// lagged the paper by even a frame at rest, or were baked at another zoom, these would fail.
final class ContentMatrixTests: InkTestCase {
  struct Bar {
    let horizontal: Bool
    let line: Double     // y of a horizontal bar, x of a vertical one (page units)
    let width: Double
    let along: Double    // where the probe crosses it (page units)
  }

  static let bars: [Bar] = [
    Bar(horizontal: true, line: 60, width: 1, along: 300), Bar(horizontal: true, line: 90, width: 2, along: 300),
    Bar(horizontal: true, line: 120, width: 4, along: 300), Bar(horizontal: true, line: 150, width: 8, along: 300),
    Bar(horizontal: false, line: 100, width: 1, along: 240), Bar(horizontal: false, line: 140, width: 2, along: 240),
    Bar(horizontal: false, line: 180, width: 4, along: 240), Bar(horizontal: false, line: 220, width: 8, along: 240),
    // The ruler's baseline (0.6 wide), probed between two ticks: on an iPhone at the 0.65 fit the bars above sit under
    // the pen toolbar, and the baseline is the horizontal ink below it.
    Bar(horizontal: true, line: 310, width: 0.6, along: 305),
  ]
  static let content = ["-RAVENINK_CALIBRATION", "1", "-RAVENINK_STROKES", "3000"]

  /// Measures every calibration bar whose probe is on screen (clear of the debug buttons and the picker) against
  /// what the camera in `r` predicts; returns how many horizontal and vertical bars it could check.
  @discardableResult
  func verifyBars(_ r: Readout, _ what: String, file: StaticString = #filePath, line: UInt = #line) throws -> (horizontal: Int, vertical: Int) {
    let pixels = try screenshot()
    // The screenshot is the whole screen (screen points × scale); the notebook's view starts at `origin` (below the app's rows, and right of
    // a phone's landscape safe area) and runs to the bottom.
    // (The window's frame may be given in the portrait axes: its long side goes with the screenshot's long side.)
    let window = app.windows.firstMatch.frame.size
    let screenWidth = pixels.width > pixels.height ? max(window.width, window.height) : min(window.width, window.height)
    let scale = Double(pixels.width) / Double(screenWidth)
    XCTAssertEqual(Double(pixels.height) / scale, Double(r.viewport.height + r.origin.y), accuracy: 2, "\(what): the screenshot is the whole screen", file: file, line: line)
    var checked = (horizontal: 0, vertical: 0)
    let vw = Double(r.viewport.width + r.origin.x), vh = Double(r.viewport.height + r.origin.y)
    func clear(_ view: CGPoint) -> Bool {
      // On screen with room to scan, and not under the debug buttons (top right) or the pen toolbar (top left).
      guard Double(view.x) > Double(r.origin.x) + 40, Double(view.x) < vw - 40, Double(view.y) > Double(r.origin.y) + 40, Double(view.y) < vh - 40 else { return false }
      // (On a phone the toolbar sits below the Dynamic Island, down to y 90, and the debug buttons are at the bottom.)
      let toolbarBand = vw < 500 ? 44.0...100.0 : 0.0...90.0
      guard !(Double(view.x) > vw - 240 && Double(view.y) < 80 && vw >= 500), !(Double(view.x) < 340 && toolbarBand.contains(Double(view.y))) else { return false }
      guard !(vw < 500 && Double(view.x) > vw - 240 && Double(view.y) > vh - 80) else { return false }
      // Nor under the template picker (bottom left).
      return !(Double(view.x) < 100 && Double(view.y) > vh - 80)
    }
    for bar in Self.bars {
      // A horizontal bar is probed at page x 300 (305), or 140 units left of it when that is covered: on the iPhone at the 0.65 fit the
      // page cannot scroll down, its bars sit 40-80 pt from the top and x 300 is under the debug buttons.
      let alongs = bar.horizontal ? [bar.along, bar.along - 140] : [bar.along]
      let points = alongs.map { bar.horizontal ? CGPoint(x: $0, y: Self.pageTop + bar.line) : CGPoint(x: bar.line, y: Self.pageTop + $0) }
      guard let view = points.map(r.viewPoint(of:)).first(where: clear) else { continue }
      let widthPx = bar.width * r.zoom * scale
      let reach = widthPx / 2 + 14
      let centrePx = Double(bar.horizontal ? view.y : view.x) * scale
      let lo = Int((centrePx - reach).rounded(.down)), hi = Int((centrePx + reach).rounded(.up))
      let limit = bar.horizontal ? pixels.height : pixels.width
      guard lo >= 0, hi < limit else { continue }
      // Five neighbouring lines across the bar, averaged.
      let probeAt = Int((Double(bar.horizontal ? view.x : view.y) * scale).rounded())
      var sum = 0.0, moment = 0.0
      let offsets = [-4, -2, 0, 2, 4]
      for d in offsets {
        for i in lo...hi {
          let c = bar.horizontal ? pixels.coverage(probeAt + d, i) : pixels.coverage(i, probeAt + d)
          sum += c
          moment += c * (Double(i) + 0.5)
        }
      }
      sum /= Double(offsets.count)
      guard sum > 0.05 else {
        XCTFail("\(what): no ink where the camera puts the \(bar.width)-wide bar at \(bar.line) (readout \(r.raw))", file: file, line: line)
        continue
      }
      let centroid = moment / Double(offsets.count) / sum
      XCTAssertEqual(centroid, centrePx, accuracy: 1.0, "\(what): the \(bar.width)-wide bar at \(bar.line) sits where the camera predicts (px)", file: file, line: line)
      XCTAssertEqual(sum, widthPx, accuracy: max(0.35, widthPx * 0.04), "\(what): the \(bar.width)-wide bar is \(bar.width) x zoom \(r.zoom) wide on screen (px)", file: file, line: line)
      if bar.horizontal { checked.horizontal += 1 } else { checked.vertical += 1 }
    }
    return checked
  }

  // MARK: Position and width at fit, 2x and the maximum

  func checkAtZoom(spreadFrom: CGFloat?, spreadTo: CGFloat?, expectedFactor: Double?, _ what: String) throws {
    let r0 = try launch(extra: Self.content)
    XCTAssertGreaterThanOrEqual(r0.strokes, 3000, "\(what): page 1 has its 3 000 strokes (and the calibration)")
    if let from = spreadFrom, let to = spreadTo {
      // About the bars, but never so near the top that a finger of the spread lands in the
      // system's top-edge area (on an iPhone at the fit the bars are 85 pt from the top, and a
      // 200 pt diagonal spread put a finger at y 38: the pinch never began). `align` brings the
      // bars back afterwards.
      let bars = r0.viewPoint(of: CGPoint(x: 300, y: Self.pageTop + 105))
      let margin = max(from, to) / 2 + 60
      let at = CGPoint(x: bars.x, y: min(max(bars.y, r0.origin.y + margin), r0.origin.y + r0.viewport.height - margin))
      MultiTouch.pinch(at: at, from: from, to: to, duration: 0.8, settle: 1.6)
    }
    var r = try atRest("\(what): zoomed")
    if let f = expectedFactor { near(r.zoom, min(r0.zoom * f, r.maxZoom), r.maxZoom * 0.01, "\(what): the zoom the gesture asked for") }

    // The horizontal bars first (page point (300, 105) in the middle), then the vertical ones.
    r = try align(CGPoint(x: 300, y: 105), to: r.screenCentre)
    let horizontal = try verifyBars(r, "\(what), horizontal bars").horizontal
    XCTAssertGreaterThan(horizontal, 0, "\(what): a horizontal bar was in view to check")
    r = try align(CGPoint(x: 160, y: 240), to: r.screenCentre)
    let vertical = try verifyBars(r, "\(what), vertical bars").vertical
    XCTAssertGreaterThan(vertical, 0, "\(what): a vertical bar was in view to check")
  }

  func testInkIsWhereTheCameraSaysAtTheFit() throws { try checkAtZoom(spreadFrom: nil, spreadTo: nil, expectedFactor: nil, "fit") }
  func testInkIsWhereTheCameraSaysAtTwiceTheFit() throws { try checkAtZoom(spreadFrom: 100, spreadTo: 200, expectedFactor: 2, "2x") }
  func testInkIsWhereTheCameraSaysAtTheMaximumZoom() throws { try checkAtZoom(spreadFrom: 30, spreadTo: 330, expectedFactor: 11, "max") }

  // MARK: After each movement

  func testInkStaysOnThePageAfterEveryMovement() throws {
    let r0 = try launch(extra: Self.content)
    var checked = 0

    // A one-finger pan.
    slowDrag(from: CGPoint(x: r0.viewport.width / 2, y: r0.viewport.height * 0.6), to: CGPoint(x: r0.viewport.width / 2, y: r0.viewport.height * 0.6 + 120))
    var r = try atRest("pan settles")
    assertSmooth(r, "pan with 3 000 strokes")
    checked += try verifyBars(r, "after a pan").horizontal

    // Pinch out, then a pinch plus pan.
    // Clear of the toolbar (on a phone it sits below the Dynamic Island, down to y 90): a finger on it is the button's.
    var pinchAt = r.viewPoint(of: CGPoint(x: 300, y: Self.pageTop + 105))
    pinchAt.y = max(pinchAt.y, 150)
    MultiTouch.pinch(at: pinchAt, from: 80, to: 170, settle: 1.4)
    r = try atRest("pinch settles")
    assertSmooth(r, "pinch with 3 000 strokes")
    checked += try verifyBars(r, "after a pinch").horizontal

    // Back to the top-left, then pinch below the fit and let it spring back.
    r = try align(CGPoint(x: 300, y: 105), to: CGPoint(x: r.viewport.width / 2, y: r.origin.y + r.viewport.height / 3))
    // About the bars, so they stay in view: about the screen centre, zooming out to the iPhone's 0.427 fit
    // left the camera at notebook y 1280, a page below the bars (the iPad's taller fit page kept them in view).
    MultiTouch.pinch(at: r.viewPoint(of: CGPoint(x: 300, y: Self.pageTop + 105)), from: 240, to: 70, settle: 1.8)
    r = try atRest("spring back settles")
    near(r.zoom, r.fit, 0.002, "back at the fit")
    assertSmooth(r, "spring back with 3 000 strokes")
    let h = try verifyBars(r, "after the spring back").horizontal
    XCTAssertGreaterThan(h, 0, "a horizontal bar in view after the spring back (\(r.raw))")
    checked += h

    // Pinch + pan in one gesture.
    let at = CGPoint(x: r.viewport.width * 0.5, y: r.viewport.height * 0.4)
    MultiTouch.pinchThenDrag(at: at, from: 80, to: 160, drag: CGVector(dx: 0, dy: 60), duration: 0.6, rest: 0.3, settle: 1.4)
    r = try atRest("pinch + pan settles")
    assertSmooth(r, "pinch + pan with 3 000 strokes")
    let afterPinchPan = try verifyBars(r, "after a pinch + pan")
    checked += afterPinchPan.horizontal + afterPinchPan.vertical

    // Rotation.
    XCUIDevice.shared.orientation = .landscapeLeft
    r = try readout(where: { $0.viewport.width > $0.viewport.height && $0.phase == "idle" }, "the view rotated", timeout: 12)
    try waitForStillScreen()
    let afterRotation = try verifyBars(r, "after rotating")
    checked += afterRotation.horizontal + afterRotation.vertical
    // (On a phone the toolbar below the Dynamic Island hides the bars in more of the movements.)
    XCTAssertGreaterThan(checked, UIDevice.current.userInterfaceIdiom == .phone ? 1 : 3, "the checks did not all skip")
  }

  // MARK: Frames with a lot of ink

  func testThousandsOfStrokesMoveWithinTheFrameBudget() throws {
    let r0 = try launch(pages: 6, extra: ["-RAVENINK_STROKES", "3000"])
    XCTAssertGreaterThanOrEqual(r0.strokes, 3000)
    XCTAssertGreaterThan(r0.segments, 3000 * 5)
    let x = r0.viewport.width / 2

    slowDrag(from: CGPoint(x: x, y: r0.viewport.height * 0.8), to: CGPoint(x: x, y: r0.viewport.height * 0.8 - 500), duration: 0.8)
    assertSmooth(try atRest("pan"), "pan, 3 000 strokes a page")

    var fling = MultiTouch.Finger(start: CGPoint(x: x, y: r0.viewport.height * 0.8), lift: 0)
    fling.move(to: CGPoint(x: x, y: r0.viewport.height * 0.8 - 250), over: 0.15)
    MultiTouch.perform([fling], settle: 0.1)
    let flung = try readout(where: { $0.phase == "idle" }, "the fling ends", timeout: 14)
    assertSmooth(flung, "fling, 3 000 strokes a page")

    MultiTouch.pinch(at: flung.screenCentre, from: 70, to: 200, settle: 1.4)
    assertSmooth(try atRest("pinch"), "pinch, 3 000 strokes a page")

    MultiTouch.pinchThenDrag(at: flung.screenCentre, from: 200, to: 80, drag: CGVector(dx: 0, dy: -120), duration: 0.6, rest: 0.3, settle: 1.4)
    assertSmooth(try atRest("pinch + pan"), "pinch + pan, 3 000 strokes a page")
  }

  /// At high zoom only the cells in view are sent to the GPU, and the picture is the same.
  func testHighZoomDrawsOnlyWhatIsInView() throws {
    let r0 = try launch(extra: Self.content)
    MultiTouch.pinch(at: r0.screenCentre, from: 30, to: 330, duration: 0.8, settle: 1.8)
    let r = try atRest("max zoom")
    XCTAssertGreaterThan(r.segments, 0)
    XCTAssertLessThan(r.drawn, r.segments / 2, "culled: \(r.raw)")
    XCTAssertGreaterThan(r.drawn, 0)
    try verifyBars(r, "culled view")
  }

  func testTenThousandStrokesOnAPageDoNotCollapse() throws {
    let r0 = try launch(extra: ["-RAVENINK_STROKES", "10000"])
    XCTAssertGreaterThanOrEqual(r0.strokes, 10000)
    let x = r0.viewport.width / 2
    slowDrag(from: CGPoint(x: x, y: r0.viewport.height * 0.8), to: CGPoint(x: x, y: r0.viewport.height * 0.8 - 400), duration: 0.8)
    let r = try atRest("pan")
    XCTAssertGreaterThan(r.frames, 0)
    XCTAssertLessThanOrEqual(r.worstMs, frameBudgetMs * 3, "10 000 strokes: worst gap \(r.worstMs) ms (\(r.raw))")
  }

  func testNothingIsDrawnWhileIdleWithInkOnThePage() throws {
    let r0 = try launch(extra: Self.content)
    Thread.sleep(forTimeInterval: 2.0)
    let later = try atRest("still idle")
    XCTAssertEqual(later.frames, r0.frames, "no frame was drawn while idle")
    XCTAssertGreaterThan(later.gpuBytes, 0)
  }

  // MARK: Persistence

  func testASavedNotebookComesBackWithTheSameInk() throws {
    let name = "ui-test-\(UUID().uuidString).rink"
    let first = try launch(extra: ["-RAVENINK_STROKES", "300", "-RAVENINK_SAVE", name])
    XCTAssertGreaterThanOrEqual(first.strokes, 300)
    app.terminate()
    let second = try launch(extra: ["-RAVENINK_LOAD", name])
    XCTAssertEqual(second.pages, first.pages)
    XCTAssertEqual(second.strokes, first.strokes, "the same strokes on the pages in view")
    XCTAssertEqual(second.segments, first.segments)
  }
}
