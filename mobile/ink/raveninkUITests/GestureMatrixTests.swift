import XCTest

/// The page-movement gesture matrix: real touches (synthesized by `MultiTouch`) against the
/// ravenink notebook, each test asserting the final camera state and that no frame hitched.
///
/// Everything is read back through the `ink-readout` label (`DiagnosticsSnapshot.readout`):
/// camera centre and zoom in page units, page count, movement phase, and the frame statistics
/// of the last gesture (reset when a gesture starts from rest).
///
/// Frame budgets (override with RAVENINK_FRAME_BUDGET_MS / RAVENINK_WORK_BUDGET_MS, passed to the
/// test runner as TEST_RUNNER_RAVENINK_...):
///   - worst gap between two frames of a run: 50 ms on the simulator (3 slots at 60 Hz); on the
///     iPad Pro use 12 (1.5 slots at 120 Hz).
///   - worst CPU time per frame: 25 ms on the simulator; on the iPad use 5.
final class GestureMatrixTests: XCTestCase {
  struct Readout {
    var zoom = 1.0
    var fit = 1.0
    var maxZoom = 1.0
    var centre = CGPoint.zero
    var viewport = CGSize.zero
    var content = CGSize.zero
    var pages = 0
    var phase = ""
    var pull = 0.0
    var frames = 0
    var worstMs = 0.0
    var workMs = 0.0
    var dropped = 0
    var raw = ""

    init?(_ label: String) {
      guard label.contains("zoom="), label.contains("centre=") else { return nil }
      raw = label
      for part in label.split(separator: " ") {
        let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
        guard kv.count == 2 else { continue }
        func pair(_ sep: Character) -> (Double, Double)? {
          let p = kv[1].split(separator: sep).compactMap { Double($0) }
          return p.count == 2 ? (p[0], p[1]) : nil
        }
        switch kv[0] {
        case "zoom": zoom = Double(kv[1]) ?? zoom
        case "fit": fit = Double(kv[1]) ?? fit
        case "maxzoom": maxZoom = Double(kv[1]) ?? maxZoom
        case "centre": if let p = pair(",") { centre = CGPoint(x: p.0, y: p.1) }
        case "viewport": if let p = pair("x") { viewport = CGSize(width: p.0, height: p.1) }
        case "content": if let p = pair("x") { content = CGSize(width: p.0, height: p.1) }
        case "pages": pages = Int(kv[1]) ?? 0
        case "phase": phase = kv[1]
        case "pull": pull = Double(kv[1]) ?? 0
        case "frames": frames = Int(kv[1]) ?? 0
        case "worstMs": worstMs = Double(kv[1]) ?? 0
        case "workMs": workMs = Double(kv[1]) ?? 0
        case "dropped": dropped = Int(kv[1]) ?? 0
        default: break
        }
      }
    }

    /// Where the page point `p` is on screen (view points).
    func viewPoint(of p: CGPoint) -> CGPoint {
      CGPoint(x: (p.x - centre.x) * zoom + viewport.width / 2, y: (p.y - centre.y) * zoom + viewport.height / 2)
    }

    /// The page point under the view point `v`.
    func pagePoint(under v: CGPoint) -> CGPoint {
      CGPoint(x: (v.x - viewport.width / 2) / zoom + centre.x, y: (v.y - viewport.height / 2) / zoom + centre.y)
    }

    var pageMidX: Double { content.width / 2 }
    var screenCentre: CGPoint { CGPoint(x: viewport.width / 2, y: viewport.height / 2) }
  }

  var app: XCUIApplication!
  let frameBudgetMs = Double(ProcessInfo.processInfo.environment["RAVENINK_FRAME_BUDGET_MS"] ?? "") ?? 50
  let workBudgetMs = Double(ProcessInfo.processInfo.environment["RAVENINK_WORK_BUDGET_MS"] ?? "") ?? 25

  override func setUp() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
  }

  override func tearDown() {
    XCUIDevice.shared.orientation = .portrait
  }

  @discardableResult
  func launch(pages: Int = 5, start: String = "top") throws -> Readout {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_PAGES", "\(pages)", "-RAVENINK_START", start]
    app.launch()
    return try readout(where: { $0.phase == "idle" && $0.viewport.width > 0 }, "the notebook opens")
  }

  /// Polls the readout until `predicate` holds and the label has stopped changing (the camera is at rest).
  func readout(where predicate: (Readout) -> Bool, _ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) throws -> Readout {
    let label = app.staticTexts["ink-readout"]
    let deadline = Date().addingTimeInterval(timeout)
    var last: Readout?
    var previous: Readout?
    repeat {
      if label.exists, let r = Readout(label.label) {
        last = r
        if predicate(r), let p = previous, p.raw == r.raw { return r }
        previous = r
      }
      Thread.sleep(forTimeInterval: 0.3)
    } while Date() < deadline
    XCTFail("\(what) — last readout: \(last?.raw ?? "none")", file: file, line: line)
    throw NSError(domain: "InkGestureMatrix", code: 1, userInfo: [NSLocalizedDescriptionKey: what])
  }

  func atRest(_ what: String, file: StaticString = #filePath, line: UInt = #line) throws -> Readout {
    try readout(where: { $0.phase == "idle" }, what, file: file, line: line)
  }

  /// No frame of the gesture was late or expensive.
  func assertSmooth(_ r: Readout, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertGreaterThan(r.frames, 0, "\(what): the gesture drew frames", file: file, line: line)
    XCTAssertLessThanOrEqual(r.worstMs, frameBudgetMs, "\(what): worst gap between frames \(r.worstMs) ms, budget \(frameBudgetMs) (\(r.raw))", file: file, line: line)
    XCTAssertLessThanOrEqual(r.workMs, workBudgetMs, "\(what): worst frame CPU time \(r.workMs) ms, budget \(workBudgetMs) (\(r.raw))", file: file, line: line)
  }

  /// One finger down, moving to `to` over `duration`, resting `rest` seconds, lifting: a drag with
  /// no flick (the finger is still when it lifts).
  func slowDrag(from: CGPoint, to: CGPoint, duration: TimeInterval = 0.7, rest: TimeInterval = 0.25, settle: TimeInterval = 0.6) {
    var f = MultiTouch.Finger(start: from, lift: 0)
    f.move(to: to, over: duration)
    f.hold(until: duration + rest)
    MultiTouch.perform([f], settle: settle)
  }

  func near(_ a: Double, _ b: Double, _ tolerance: Double, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a, b, accuracy: tolerance, message, file: file, line: line)
  }

  // MARK: Launch

  func testOpensFitToWidthAtTheTop() throws {
    let r = try launch()
    near(r.zoom, r.fit, 0.002, "opens at the fit")
    // ravenh's fit: the page is 0.65 of the screen's width, centred (542 pt of an 834 pt iPad).
    near(r.content.width * r.zoom, 0.65 * r.viewport.width, 0.5, "the page is 65 % of the viewport's width")
    near(Double(r.centre.x), r.pageMidX, 0.5, "page centred across")
    near(Double(r.centre.y), r.viewport.height / 2 / r.zoom, 0.5, "top of the first page at the top of the screen")
    XCTAssertEqual(r.pages, 5)
    XCTAssertEqual(r.phase, "idle")
  }

  // MARK: Pan

  func testOneFingerPanFollowsTheFingerOneToOne() throws {
    let r0 = try launch()
    let x = r0.viewport.width / 2
    slowDrag(from: CGPoint(x: x, y: r0.viewport.height * 0.75), to: CGPoint(x: x, y: r0.viewport.height * 0.75 - 300))
    let r = try atRest("pan settles")
    near(Double(r.centre.y - r0.centre.y), 300 / r0.zoom, 3 / r0.zoom + 0.5, "the content moved exactly as far as the finger")
    near(Double(r.centre.x), r0.pageMidX, 0.5, "no sideways drift at the fit")
    near(r.zoom, r0.zoom, 1e-3, "a pan does not zoom")
    assertSmooth(r, "one-finger pan")
  }

  func testTwoFingerPanMovesTheSame() throws {
    let r0 = try launch()
    let c = CGPoint(x: r0.viewport.width / 2, y: r0.viewport.height * 0.7)
    MultiTouch.restThenTwoFingerDrag(from: c, by: CGVector(dx: 0, dy: -240), rest: 0.2, duration: 0.7, settle: 0.8)
    let r = try atRest("two-finger pan settles")
    XCTAssertGreaterThan(Double(r.centre.y - r0.centre.y), 200 / r0.zoom, "two fingers scroll too")
    near(r.zoom, r0.zoom, 1e-3, "a two-finger pan does not zoom")
    assertSmooth(r, "two-finger pan")
  }

  func testFlingCoastsPastTheFingerAndStops() throws {
    let r0 = try launch(pages: 8)
    let x = r0.viewport.width / 2
    var f = MultiTouch.Finger(start: CGPoint(x: x, y: r0.viewport.height * 0.8), lift: 0)
    f.move(to: CGPoint(x: x, y: r0.viewport.height * 0.8 - 200), over: 0.15)
    MultiTouch.perform([f], settle: 0.1)
    let r = try readout(where: { $0.phase == "idle" }, "the fling ends", timeout: 12)
    XCTAssertGreaterThan(Double(r.centre.y - r0.centre.y), 1.5 * 200 / r0.zoom, "momentum carried the content well past where the finger lifted")
    assertSmooth(r, "fling")
  }

  func testAFingerDuringMomentumStopsItWhereItIs() throws {
    let r0 = try launch(pages: 8)
    let x = r0.viewport.width / 2
    var f = MultiTouch.Finger(start: CGPoint(x: x, y: r0.viewport.height * 0.8), lift: 0)
    f.move(to: CGPoint(x: x, y: r0.viewport.height * 0.8 - 300), over: 0.2)
    MultiTouch.perform([f], settle: 0.15)
    let moving = Readout(app.staticTexts["ink-readout"].label)
    XCTAssertEqual(moving?.phase, "free", "still coasting 150 ms after the lift")
    var tap = MultiTouch.Finger(start: CGPoint(x: x, y: r0.viewport.height * 0.5), lift: 0)
    tap.hold(until: 0.3)
    MultiTouch.perform([tap], settle: 0.1)
    let stopped = try atRest("the touch stopped the coast")
    Thread.sleep(forTimeInterval: 1.0)
    let later = try atRest("still at rest")
    near(Double(later.centre.y), Double(stopped.centre.y), 0.01, "nothing carried on after the touch")
    XCTAssertGreaterThan(Double(stopped.centre.y - r0.centre.y), 100 / r0.zoom, "it had moved before the touch")
  }

  // MARK: Zoom

  func testPinchOutZoomsInAboutTheFingers() throws {
    let r0 = try launch()
    let at = CGPoint(x: r0.viewport.width * 0.65, y: r0.viewport.height * 0.4)
    let p0 = r0.pagePoint(under: at)
    MultiTouch.pinch(at: at, from: 80, to: 240)
    let r = try atRest("pinch settles")
    near(r.zoom / r0.zoom, 3, 0.15, "zoom followed the spread (3×)")
    let seen = r.viewPoint(of: p0)
    // The fingers' centre drifts by the synthesizer's lead (0, 24); the page point went with it.
    near(Double(seen.x), Double(at.x), 8, "the page point under the fingers stayed (x)")
    near(Double(seen.y), Double(at.y) + 24, 8, "the page point under the fingers stayed (y)")
    assertSmooth(r, "pinch out")
  }

  func testPinchInBelowFitSpringsBackToTheMiddle() throws {
    let r0 = try launch()
    let at = CGPoint(x: r0.viewport.width * 0.35, y: r0.viewport.height * 0.5)
    MultiTouch.pinch(at: at, from: 240, to: 90, settle: 1.6)
    let r = try atRest("the page springs back")
    near(r.zoom, r0.fit, 0.002, "back at the fit")
    near(Double(r.centre.x), r0.pageMidX, 0.5, "centred across")
    XCTAssertGreaterThanOrEqual(Double(r.centre.y), r0.viewport.height / 2 / r.zoom - 0.5, "not above the top")
    assertSmooth(r, "pinch below fit")
  }

  func testPinchPastTheMaximumBouncesBack() throws {
    let r0 = try launch()
    let at = r0.screenCentre
    // 20x the spread: well past the maximum (about 9.5x the fit).
    MultiTouch.pinch(at: at, from: 20, to: 400, duration: 0.8, settle: 1.6)
    let r = try atRest("zoom bounce settles")
    near(r.zoom, r0.maxZoom, r0.maxZoom * 0.002, "bounced back to the maximum")
    assertSmooth(r, "pinch past max")
  }

  func testPinchPlusPanAtTheSameTime() throws {
    let r0 = try launch()
    let at = CGPoint(x: r0.viewport.width * 0.5, y: r0.viewport.height * 0.55)
    let p0 = r0.pagePoint(under: at)
    // The fingers rest before lifting: lifting while they move is a fling (testFlingCoastsPastTheFingerAndStops).
    MultiTouch.pinchThenDrag(at: at, from: 80, to: 200, drag: CGVector(dx: 0, dy: -160), duration: 0.6, rest: 0.3, settle: 1.4)
    let r = try atRest("pinch + pan settles")
    near(r.zoom / r0.zoom, 2.5, 0.2, "zoomed by the spread ratio")
    // Start centroid = `at` + (0, -24) lead; end = that + (0, -160).
    let seen = r.viewPoint(of: p0)
    near(Double(seen.x), Double(at.x), 10, "x")
    near(Double(seen.y), Double(at.y) - 24 - 160, 12, "the page point followed the fingers through zoom and pan")
    assertSmooth(r, "pinch + pan")
  }

  func testPanThenPinchWithoutLifting() throws {
    let r0 = try launch()
    MultiTouch.dragThenPinch(at: r0.screenCentre, drag: CGVector(dx: 0, dy: -200), from: 80, to: 200, duration: 0.6, settle: 1.4)
    let r = try atRest("pan + pinch settles")
    near(r.zoom / r0.zoom, 2.5, 0.2, "zoomed by the spread ratio")
    XCTAssertGreaterThan(Double(r.centre.y - r0.centre.y), 30, "and it moved down the notebook")
    assertSmooth(r, "pan + pinch")
  }

  func testZoomedPageBeyondTheScreenPansFreelyAndStopsAtItsEdges() throws {
    let r0 = try launch()
    MultiTouch.pinch(at: r0.screenCentre, from: 60, to: 240, settle: 1.0)
    let zoomed = try atRest("zoomed in")
    let before = zoomed.centre
    slowDrag(from: CGPoint(x: 80, y: r0.viewport.height / 2), to: CGPoint(x: r0.viewport.width - 80, y: r0.viewport.height / 2), duration: 0.6, settle: 1.2)
    let r = try atRest("sideways pan settles")
    XCTAssertLessThan(r.centre.x, before.x, "dragging right moves the view left across the page")
    // Never further than the page's own edge (no free room past the content).
    XCTAssertGreaterThanOrEqual(Double(r.centre.x), r.viewport.width / 2 / r.zoom - 0.5, "left edge of the page does not pass the screen edge")
    assertSmooth(r, "sideways pan while zoomed")
  }

  // MARK: Edges and pull to add

  func testPullingPastTheEndAddsAPageAndGlidesToIt() throws {
    let r0 = try launch(pages: 2, start: "bottom")
    let x = r0.viewport.width / 2
    // The hint itself ("release to add page") is checked by screenshot in review, not here: queried
    // mid-gesture (MultiTouch's `during`), XCUITest reported no `ink-pull-label` while a simulator
    // screenshot taken at the same moment showed it.
    var f = MultiTouch.Finger(start: CGPoint(x: x, y: r0.viewport.height * 0.8), lift: 0)
    f.move(to: CGPoint(x: x, y: r0.viewport.height * 0.8 - 480), over: 0.8)
    f.hold(until: 1.3)
    MultiTouch.perform([f], settle: 0.5)
    let r = try readout(where: { $0.pages == 3 && $0.phase == "idle" }, "a third page is added and the view settles", timeout: 12)
    // The new page's top (less the 20-unit top padding; two Letter pages of 792 + 18 gaps above it) is at
    // the top of the screen, unless the screen is taller than the page (an iPhone in portrait):
    // then the camera stops at the end of the notebook, with the whole new page in view.
    let top = 20.0 + 2 * (792.0 + 18.0) - 20.0
    let visibleHeight = r.viewport.height / r.zoom
    let expected = min(top, r.content.height - visibleHeight)
    near(Double(r.centre.y) - visibleHeight / 2, expected, 1.0, "the view glided to the top of the new page")
    XCTAssertLessThanOrEqual(Double(r.centre.y) - visibleHeight / 2, top + 0.5, "the new page's top is in view")
    assertSmooth(r, "pull to add")
  }

  func testAShortPullDoesNotAddAPage() throws {
    let r0 = try launch(pages: 2, start: "bottom")
    let x = r0.viewport.width / 2
    slowDrag(from: CGPoint(x: x, y: r0.viewport.height * 0.8), to: CGPoint(x: x, y: r0.viewport.height * 0.8 - 90), duration: 0.6, settle: 1.0)
    let r = try atRest("the short pull springs back")
    XCTAssertEqual(r.pages, 2, "no page was added")
    near(Double(r.centre.y), Double(r0.centre.y), 1.0, "back at the end of the notebook")
    assertSmooth(r, "short pull")
  }

  func testDraggingPastTheTopSpringsBack() throws {
    let r0 = try launch()
    let x = r0.viewport.width / 2
    slowDrag(from: CGPoint(x: x, y: r0.viewport.height * 0.3), to: CGPoint(x: x, y: r0.viewport.height * 0.3 + 350), duration: 0.6, settle: 1.2)
    let r = try atRest("rubber band settles")
    near(Double(r.centre.y), Double(r0.centre.y), 0.5, "back at the top")
    assertSmooth(r, "overscroll at the top")
  }

  // MARK: Rotation

  func testRotationKeepsThePointUnderTheScreenCentre() throws {
    let r0 = try launch()
    // Zoom in and move somewhere in the middle first.
    MultiTouch.pinch(at: r0.screenCentre, from: 60, to: 180, settle: 1.0)
    slowDrag(from: CGPoint(x: r0.viewport.width / 2, y: r0.viewport.height * 0.8), to: CGPoint(x: r0.viewport.width / 2, y: r0.viewport.height * 0.3), settle: 1.0)
    let before = try atRest("positioned")
    XCUIDevice.shared.orientation = .landscapeLeft
    let after = try readout(where: { $0.viewport.width > $0.viewport.height && $0.phase == "idle" }, "the view rotated", timeout: 12)
    near(Double(after.centre.x), Double(before.centre.x), 1.5, "same page point under the screen centre (x)")
    near(Double(after.centre.y), Double(before.centre.y), 1.5, "same page point under the screen centre (y)")
    near(after.zoom, before.zoom, before.zoom * 0.01, "zoom unchanged by a rotation while zoomed in")
  }

  func testRotationAtTheFitFollowsTheNewFit() throws {
    let r0 = try launch()
    XCUIDevice.shared.orientation = .landscapeLeft
    let after = try readout(where: { $0.viewport.width > $0.viewport.height && $0.phase == "idle" }, "the view rotated", timeout: 12)
    near(after.zoom, 0.65 * after.viewport.width / r0.content.width, 0.002, "the page is 65 % of the new width")
    near(Double(after.centre.x), r0.pageMidX, 0.5, "still centred")
    XCUIDevice.shared.orientation = .portrait
    let back = try readout(where: { $0.viewport.width < $0.viewport.height && $0.phase == "idle" }, "rotated back", timeout: 12)
    near(back.zoom, r0.fit, 0.002, "back to the portrait fit")
  }
}
