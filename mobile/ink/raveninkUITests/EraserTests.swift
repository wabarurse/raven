import XCTest
import UIKit

/// The eraser, driven by a finger (the simulator has no Pencil; the app starts with "draw with Pencil only" off, so one finger
/// draws or erases and two move the page). What these prove is the engine's side: it erases at touch-down, the ink goes in the
/// frame the ring passes it (looked at while the finger is still down), the ring and the erased band have the same size in page
/// units at every zoom, one undo step gives back the identical page, the erasure survives a relaunch, and the pen still works.
final class EraserTests: InkTestCase {
  static let flags = ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_PEN", "thickness=3,sensitivity=0,sharpness=0,color=FFFFFF"]
  static let blankPage = ["-RAVENINK_CALIBRATION", "1"]
  /// The eraser's diameter in page units for the tests that measure it.
  static let size = 20.0
  /// The eraser in hand. Most tests erase more than once, so it stays in hand (auto deselect off) unless the test is about it.
  static func eraser(_ size: Double = EraserTests.size, _ mode: String = "precise", autoDeselect: Bool = false) -> [String] { ["-RAVENINK_ERASER", "size=\(size),mode=\(mode),autoDeselect=\(autoDeselect)"] }
  let eraserBudgetMs = Double(ProcessInfo.processInfo.environment["RAVENINK_ERASER_CPU_BUDGET_MS"] ?? "") ?? 1.0

  override func setUp() {
    super.setUp()
    panWithTwoFingers = true
  }

  // MARK: Helpers

  func path(_ points: [CGPoint], over duration: TimeInterval, hold: TimeInterval = 0) -> MultiTouch.Finger {
    var f = MultiTouch.Finger(start: points[0], lift: 0)
    let step = duration / Double(max(points.count - 1, 1))
    for p in points.dropFirst() { f.move(to: p, over: step) }
    if hold > 0 { f.hold(until: duration + hold) }
    return f
  }

  func line(from: CGPoint, to: CGPoint, segments: Int = 12) -> [CGPoint] {
    (0...segments).map { i in
      let t = CGFloat(i) / CGFloat(segments)
      return CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
    }
  }

  func draw(_ points: [CGPoint], over duration: TimeInterval) {
    MultiTouch.perform([path(points, over: duration)], settle: 0.8)
  }

  func currentReadout() -> Readout? { Readout(app.staticTexts["ink-readout"].label) }

  /// Presses the finger at `p` without moving for `hold` seconds, and runs `during` while it is down.
  func press(at p: CGPoint, hold: TimeInterval = 1.0, during: [(TimeInterval, () -> Void)] = []) {
    var f = MultiTouch.Finger(start: p, lift: 0)
    f.hold(until: hold)
    MultiTouch.perform([f], settle: 1.0, during: during)
  }

  func selectEraser() {
    app.buttons["eraser-button"].tap()
    XCTAssertEqual(app.buttons["eraser-button"].value as? String, "selected", "the toolbar shows the eraser in hand")
  }

  /// The pixel columns of the gap in a horizontal line around `x` along row `y` (device pixels), and its width in page units.
  func gap(in shot: Pixels, row y: Int, around x: Int, scale: Double, zoom: Double) -> (width: Double, left: Int, right: Int)? {
    guard shot.coverage(x, y) < 0.3 else { return nil }
    var l = x, r = x
    while l > 0, shot.coverage(l - 1, y) < 0.5 { l -= 1 }
    while r < shot.width - 1, shot.coverage(r + 1, y) < 0.5 { r += 1 }
    guard l > 0, r < shot.width - 1 else { return nil }
    return (Double(r - l + 1) / (scale * zoom), l, r)
  }

  func zoomAndAlign(spreadFrom: CGFloat?, spreadTo: CGFloat?, flags: [String], what: String) throws -> Readout {
    let r0 = try launch(extra: flags)
    if let from = spreadFrom, let to = spreadTo { MultiTouch.pinch(at: r0.screenCentre, from: from, to: to, duration: 0.8, settle: 1.6) }
    let r = try atRest("\(what): zoomed")
    return try align(CGPoint(x: 300, y: 520), to: r.screenCentre)
  }

  // MARK: Touch-down

  func testATapErasesAtTouchDownWhileTheFingerIsStillDownAndWithoutMoving() throws {
    let r0 = try launch(extra: Self.flags + Self.blankPage + Self.eraser(40))
    var r = try align(CGPoint(x: 300, y: 520), to: r0.screenCentre)
    let c = r.screenCentre
    let half = lineHalf(r)
    draw(line(from: CGPoint(x: c.x - half, y: c.y), to: CGPoint(x: c.x + half, y: c.y)), over: 0.8)
    r = try atRest("the line")
    let base = r0.strokes
    XCTAssertEqual(r.strokes, base + 1)
    let scale = Double(try screenshot().width) / Double(r.viewport.width)
    let before = try screenshot()
    XCTAssertGreaterThan(before.coverage(Int(Double(c.x) * scale), Int(Double(c.y) * scale)), 0.8, "there is ink under the finger-to-be")

    selectEraser()
    var duringShot: Pixels?
    var duringReadout: Readout?
    press(at: c, hold: 1.4, during: [(0.7, { duringShot = try? self.screenshot(); duringReadout = self.currentReadout() })])
    let shot = try XCTUnwrap(duringShot, "a frame was captured while the finger was down")
    let live = try XCTUnwrap(duringReadout)
    XCTAssertTrue(live.ringUp, "the ring is up while the finger is down (\(live.raw))")
    XCTAssertGreaterThanOrEqual(live.eraserCut, 1, "the stroke was cut at touch-down, with no move (\(live.raw))")
    XCTAssertEqual(live.strokes, base + 2, "the line is in two pieces while the finger is still down")
    XCTAssertLessThan(shot.coverage(Int(Double(c.x) * scale), Int(Double(c.y) * scale)), 0.4, "the ink under the ring is gone before the finger lifts")
    // Ink outside the ring stays: 40 units of size is 20 units of radius.
    let reach = CGFloat(20 * live.zoom)   // the ring's radius on the glass
    XCTAssertGreaterThan(shot.coverage(Int(Double(c.x + reach + 14) * scale), Int(Double(c.y) * scale)), 0.8, "the line just beyond the ring is still there")
    XCTAssertLessThan(shot.coverage(Int(Double(c.x + reach - 14) * scale), Int(Double(c.y) * scale)), 0.4, "and gone just inside it")
    r = try atRest("lifted")
    XCTAssertFalse(r.ringUp, "the ring goes at lift")
    XCTAssertEqual(r.undo, 2, "the line and one erase")
  }

  // MARK: Same size on the page at every zoom

  func checkErasedBand(spreadFrom: CGFloat?, spreadTo: CGFloat?, _ what: String) throws {
    var r = try zoomAndAlign(spreadFrom: spreadFrom, spreadTo: spreadTo, flags: Self.flags + Self.blankPage + Self.eraser(), what: what)
    let c = r.screenCentre
    let half = lineHalf(r)
    draw(line(from: CGPoint(x: c.x - half, y: c.y), to: CGPoint(x: c.x + half, y: c.y)), over: 0.8)
    selectEraser()
    press(at: c, hold: 0.6)
    r = try atRest("\(what): erased")
    let shot = try screenshot()
    let scale = Double(shot.width) / Double(r.viewport.width)
    let g = try XCTUnwrap(gap(in: shot, row: Int((Double(c.y) * scale).rounded()), around: Int((Double(c.x) * scale).rounded()), scale: scale, zoom: r.zoom), "\(what): the line has a gap under the tap")
    // The centre line is cut 10 + 1.5 either side of the tap, so the round caps of the two pieces (radius 1.5) end exactly at the
    // ring's edge: the visible gap is the ring's diameter, 20 page units, whatever the zoom.
    // (1.6 units, or three device pixels where a pixel is wider than that: at the fit on a phone a pixel is 0.8 units and the two edges each land on whichever
    // pixel the view's sub-pixel position puts them.)
    let tolerance = max(1.6, 3.2 / (scale * r.zoom))
    XCTAssertEqual(g.width, Self.size, accuracy: tolerance, "\(what): the erased band is \(Self.size) page units at zoom \(r.zoom)")
    XCTAssertEqual(Double(g.left + g.right) / 2 / scale, Double(c.x), accuracy: 2.0, "\(what): centred on the finger")
  }

  func testTheErasedBandIsTheSameWidthOnThePageAtTheFit() throws { try checkErasedBand(spreadFrom: nil, spreadTo: nil, "fit") }
  func testTheErasedBandIsTheSameWidthOnThePageAtTwiceTheFit() throws { try checkErasedBand(spreadFrom: 100, spreadTo: 200, "2x") }
  func testTheErasedBandIsTheSameWidthOnThePageAtTheMaximumZoom() throws { try checkErasedBand(spreadFrom: 30, spreadTo: 330, "max") }

  /// The ring's outer diameter on the glass is the size times the zoom, measured from the screenshot while the finger is down.
  func checkRing(spreadFrom: CGFloat?, spreadTo: CGFloat?, _ what: String) throws {
    let r = try zoomAndAlign(spreadFrom: spreadFrom, spreadTo: spreadTo, flags: Self.flags + Self.blankPage + Self.eraser(), what: what)
    let c = r.screenCentre
    selectEraser()
    var shot: Pixels?
    var live: Readout?
    press(at: c, hold: 1.2, during: [(0.6, { shot = try? self.screenshot(); live = self.currentReadout() })])
    let pixels = try XCTUnwrap(shot)
    let now = try XCTUnwrap(live)
    XCTAssertTrue(now.ringUp)
    let scale = Double(pixels.width) / Double(now.viewport.width)
    let y = Int((Double(c.y) * scale).rounded()), x0 = Int((Double(c.x) * scale).rounded())
    let expected = Self.size * now.zoom * scale
    var right = x0, left = x0
    for x in x0..<min(pixels.width, x0 + Int(expected) + 30) where pixels.value(x, y) > 0.6 { right = x }
    for x in stride(from: x0, through: max(0, x0 - Int(expected) - 30), by: -1) where pixels.value(x, y) > 0.6 { left = x }
    XCTAssertEqual(Double(right - left + 1), expected, accuracy: 3.5, "\(what): the ring is \(Self.size) page units across: \(expected) px at zoom \(now.zoom)")
  }

  func testTheRingIsTheSizeTimesTheZoomAtTheFit() throws { try checkRing(spreadFrom: nil, spreadTo: nil, "fit") }
  func testTheRingIsTheSizeTimesTheZoomAtTwiceTheFit() throws { try checkRing(spreadFrom: 100, spreadTo: 200, "2x") }
  func testTheRingIsTheSizeTimesTheZoomAtTheMaximumZoom() throws { try checkRing(spreadFrom: 30, spreadTo: 330, "max") }

  // MARK: Thousands of strokes

  /// The ink in the band the ring swept (its inner 60 %), as a pixel count.
  func inkInBand(_ shot: Pixels, from: CGPoint, to: CGPoint, halfHeight: Double, scale: Double) -> Int {
    var n = 0
    let x0 = Int(Double(min(from.x, to.x)) * scale), x1 = Int(Double(max(from.x, to.x)) * scale)
    let y0 = Int((Double(from.y) - halfHeight) * scale), y1 = Int((Double(from.y) + halfHeight) * scale)
    for y in stride(from: max(y0, 0), to: min(y1, shot.height), by: 2) {
      for x in stride(from: max(x0, 0), to: min(x1, shot.width), by: 2) where shot.coverage(x, y) > 0.5 { n += 1 }
    }
    return n
  }

  func testInkGoesInTheFrameTheRingPassesItOnAPageOfThreeThousandStrokesNotAtLift() throws {
    let r0 = try launch(pages: 3, extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_STROKES", "3000", "-RAVENINK_TOOL", "eraser"] + Self.eraser(60))
    XCTAssertGreaterThanOrEqual(r0.strokes, 3000)
    let y = r0.viewport.height / 2
    let from = CGPoint(x: 120, y: y), to = CGPoint(x: r0.viewport.width - 120, y: y)
    let before = try screenshot()
    let scale = Double(before.width) / Double(r0.viewport.width)
    let band = 0.3 * 60 * r0.zoom   // the inner 60 % of the ring's diameter, so neither its edge nor the finger's tint is in it
    let inkBefore = inkInBand(before, from: from, to: to, halfHeight: band, scale: scale)
    XCTAssertGreaterThan(inkBefore, 200, "there is ink in the path of the ring (otherwise this test proves nothing)")

    var during: Pixels?
    var live: Readout?
    // Down at the left, across in 2 s (points about 90 ms apart so each arrives as its own event), then HOLD: the picture is taken
    // with the finger still down, long after the ring passed.
    let f = path(line(from: from, to: to, segments: 22), over: 2.0, hold: 1.6)
    MultiTouch.perform([f], settle: 1.0, during: [(3.2, { during = try? self.screenshot(); live = self.currentReadout() })])
    let shot = try XCTUnwrap(during)
    let l = try XCTUnwrap(live)
    XCTAssertTrue(l.ringUp, "still down (\(l.raw))")
    let inkDuring = inkInBand(shot, from: CGPoint(x: from.x + 40, y: y), to: CGPoint(x: to.x - 40, y: y), halfHeight: band, scale: scale)
    let comparable = inkInBand(before, from: CGPoint(x: from.x + 40, y: y), to: CGPoint(x: to.x - 40, y: y), halfHeight: band, scale: scale)
    XCTAssertLessThan(Double(inkDuring), Double(comparable) * 0.03, "the swept band is clear while the finger is still down: \(inkDuring) of \(comparable) ink pixels left")
    XCTAssertGreaterThan(l.eraserCut + l.eraserRemoved, 20, "many strokes were cut (\(l.raw))")

    let r = try atRest("lifted")
    XCTAssertEqual(r.undo, 1, "one undo step for the whole drag")
    XCTAssertEqual(r.rebuilds, l.rebuilds, "no page was rebuilt by lifting")
    assertSmooth(r, "erasing across 3 000 strokes")
    XCTAssertLessThanOrEqual(r.eraserCpuMs, eraserBudgetMs, "eraser CPU per batch with 3 000 strokes on the page (\(r.raw))")
  }

  func testNoPageIsRebuiltWhileErasingAndUndoGivesBackThePixelIdenticalPage() throws {
    let r0 = try launch(pages: 3, extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_STROKES", "3000", "-RAVENINK_TOOL", "eraser"] + Self.eraser(40))
    let y = r0.viewport.height / 2
    let a = try screenshot()
    let scale = Double(a.width) / Double(r0.viewport.width)
    let builds = r0.rebuilds
    MultiTouch.perform([path(line(from: CGPoint(x: 100, y: y), to: CGPoint(x: r0.viewport.width - 100, y: y), segments: 16), over: 1.4)], settle: 1.0)
    var r = try atRest("erased")
    let b = try screenshot()
    XCTAssertEqual(r.undo, 1)
    XCTAssertGreaterThan(differingPixels(a, b, belowRow: Int(100 * scale)), 300, "the erase changed the page")
    XCTAssertEqual(r.rebuilds, builds, "a gesture of \(r.edits) edits rebuilt no page")
    XCTAssertGreaterThan(r.edits, 5)
    XCTAssertGreaterThan(r.dead, 0)

    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.undo == 0 && $0.redo == 1 }, "undone")
    let c = try screenshot()
    XCTAssertEqual(differingPixels(a, c, belowRow: Int(100 * scale)), 0, "undo restores a pixel-identical page")
    app.buttons["redo-button"].tap()
    r = try readout(where: { $0.undo == 1 && $0.redo == 0 }, "redone")
    let d = try screenshot()
    XCTAssertEqual(differingPixels(b, d, belowRow: Int(100 * scale)), 0, "redo gives the erased page again, pixel for pixel")
    XCTAssertEqual(r.rebuilds, builds, "and neither rebuilt a page")
  }

  // MARK: Modes and settings

  func testStrokeModeRemovesTheWholeStrokeAndTheSizeSliderSetsTheSize() throws {
    let r0 = try launch(extra: Self.flags + Self.blankPage + Self.eraser(20))
    var r = try align(CGPoint(x: 300, y: 520), to: r0.screenCentre)
    let c = r.screenCentre
    let base = r0.strokes
    let half = lineHalf(r)
    draw(line(from: CGPoint(x: c.x - half, y: c.y), to: CGPoint(x: c.x + half, y: c.y)), over: 0.8)
    r = try atRest("the line")
    XCTAssertEqual(r.strokes, base + 1)

    selectEraser()
    app.buttons["eraser-button"].tap()   // the tool in hand again: its popover
    let slider = app.sliders["eraser-size"]
    XCTAssertTrue(slider.waitForExistence(timeout: 5))
    slider.adjust(toNormalizedSliderPosition: 0.5)
    r = try readout(where: { (Double($0.eraserSetting.split(separator: "/").first ?? "") ?? 0) > 14 && (Double($0.eraserSetting.split(separator: "/").first ?? "") ?? 99) < 30 }, "the size slider set a size near the middle of the logarithmic scale (3...150: about 21)")
    app.segmentedControls["eraser-mode"].buttons["stroke"].tap()
    r = try readout(where: { $0.eraserSetting.hasSuffix("/stroke") }, "the mode toggle")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.96)).tap()   // closes the popover
    Thread.sleep(forTimeInterval: 0.5)

    press(at: CGPoint(x: c.x - (half - 10), y: c.y), hold: 0.6)
    r = try atRest("stroke mode")
    XCTAssertEqual(r.strokes, base, "the whole line went, though the ring touched one end of it")
    XCTAssertEqual(r.undo, 2)
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.undo == 1 }, "undone")
    XCTAssertEqual(r.strokes, base + 1, "and one undo brings the line back whole")
  }

  func testTheErasureSurvivesAKillAndRelaunch() throws {
    let name = "ui-eraser-\(UUID().uuidString)"
    let flags = Self.flags + Self.blankPage + Self.eraser() + ["-RAVENINK_NOTEBOOK", name]
    let r0 = try launch(extra: flags + ["-RAVENINK_FRESH", "1"])
    var r = try align(CGPoint(x: 300, y: 520), to: r0.screenCentre)
    // Page point (300, 520) of page 1 wherever the align left it: on an iPhone at the 0.65 fit the screen centre is on
    // page 2, and page 1 (the calibration) would not be saved, so the relaunch would not bring it back.
    let c = r.viewPoint(of: CGPoint(x: 300, y: Self.pageTop + 520))
    let half = lineHalf(r)
    draw(line(from: CGPoint(x: c.x - half, y: c.y), to: CGPoint(x: c.x + half, y: c.y)), over: 0.8)
    let base = r0.strokes
    selectEraser()
    press(at: c, hold: 0.5)
    r = try readout(where: { $0.strokes == base + 2 && $0.saves >= 1 && !$0.raw.contains("unsaved=1") }, "the erasure was autosaved", timeout: 15)
    let zoom = r.zoom
    let centre = r.centre
    app.terminate()

    let r1 = try launch(extra: Self.flags + Self.eraser() + ["-RAVENINK_NOTEBOOK", name])
    XCTAssertEqual(r1.strokes, base + 2, "the two pieces are on the page after a relaunch (\(r1.raw))")
    let aligned = try align(CGPoint(x: 300, y: 520), to: r1.screenCentre)
    let shot = try screenshot()
    let scale = Double(shot.width) / Double(aligned.viewport.width)
    _ = (zoom, centre)
    let at = aligned.viewPoint(of: CGPoint(x: 300, y: Self.pageTop + 520))
    let g = try XCTUnwrap(gap(in: shot, row: Int((Double(at.y) * scale).rounded()), around: Int((Double(at.x) * scale).rounded()), scale: scale, zoom: aligned.zoom), "the gap is still there")
    XCTAssertEqual(g.width, Self.size, accuracy: 1.6)
  }

  func testTheToolBeforeTheEraserComesBackAfterAnEraseAndStaysWhenAutoDeselectIsOff() throws {
    let r0 = try launch(extra: Self.flags + Self.blankPage + Self.eraser(autoDeselect: true))
    var r = try align(CGPoint(x: 300, y: 520), to: r0.screenCentre)
    let c = r.screenCentre
    let base = r0.strokes
    let half = lineHalf(r)
    func drawAndErase() throws -> Readout {
      draw(line(from: CGPoint(x: c.x - half, y: c.y), to: CGPoint(x: c.x + half, y: c.y)), over: 0.8)
      selectEraser()
      press(at: c, hold: 0.5)
      return try atRest("erased")
    }
    r = try drawAndErase()
    XCTAssertEqual(r.tool, "pen", "the pen, in hand before the eraser, is back after the erase")
    XCTAssertEqual(app.buttons["pen-button"].value as? String, "selected")
    XCTAssertEqual(r.strokes, base + 2, "the line is in two pieces")
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.strokes == base + 1 }, "one undo brings the line back whole")

    app.buttons["eraser-button"].tap()
    app.buttons["eraser-button"].tap()   // in hand: its popover
    let toggle = app.switches["eraser-auto-deselect"]
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, "1", "on by default")
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()   // the switch, at the row's right end
    XCTAssertEqual(toggle.value as? String, "0")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.96)).tap()   // closes the popover
    Thread.sleep(forTimeInterval: 0.5)
    press(at: c, hold: 0.5)
    r = try atRest("erased again")
    XCTAssertEqual(r.tool, "eraser", "with the option off the eraser stays in hand")
  }

  func testThePenStillWorksAfterErasing() throws {
    let r0 = try launch(extra: Self.flags + Self.blankPage + Self.eraser())
    var r = try align(CGPoint(x: 300, y: 520), to: r0.screenCentre)
    let c = r.screenCentre
    let base = r0.strokes
    let half = lineHalf(r)
    draw(line(from: CGPoint(x: c.x - half, y: c.y), to: CGPoint(x: c.x + half, y: c.y)), over: 0.8)
    selectEraser()
    press(at: c, hold: 0.5)
    r = try atRest("erased")
    XCTAssertEqual(r.tool, "eraser")
    app.buttons["pen-button"].tap()
    r = try readout(where: { $0.tool == "pen" }, "the pen is back in hand")
    XCTAssertEqual(app.buttons["pen-button"].value as? String, "selected")
    let y2 = c.y + 60
    draw(line(from: CGPoint(x: c.x - half + 30, y: y2), to: CGPoint(x: c.x + half - 30, y: y2)), over: 0.8)
    r = try atRest("drawn again")
    XCTAssertEqual(r.strokes, base + 3, "the line's two pieces and the new line")
    XCTAssertEqual(r.undo, 3)
    let shot = try screenshot()
    let scale = Double(shot.width) / Double(r.viewport.width)
    XCTAssertGreaterThan(shot.coverage(Int(Double(c.x) * scale), Int(Double(y2) * scale)), 0.8, "the new line is under the finger's path")
  }
}
