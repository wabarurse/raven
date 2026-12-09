import XCTest

/// The plan's new matrix cases (`.claude/plans/2026-11-17-ravenh-goodnotes-feel.md`
/// §5, E1–E8), on the real app with real touches. The simulator has no Apple
/// Pencil, so these run under `.anyInput` (`-hnote.pencilSeen 0`: a finger
/// inks, exactly as on an iPhone or a Pencil-less iPad) — the finger then
/// drives PencilKit's own `PKEraserTool` and ravenh's sized stroke eraser through
/// the same recognizers a Pencil does. Preferences are set with launch
/// arguments (the UserDefaults argument domain), as a user would in Settings.
/// Everything is read back through `gesture-readout`
/// (`strokes= markers= masked= tool= scribbles=`).
final class EraserMatrixTests: XCTestCase {
  struct Readout {
    var raw = ""
    var values: [String: String] = [:]
    init?(_ label: String) {
      guard label.contains("strokes=") else { return nil }
      raw = label
      for token in label.split(separator: " ") {
        let parts = token.split(separator: "=", maxSplits: 1)
        if parts.count == 2 { values[String(parts[0])] = String(parts[1]) }
      }
    }
    func int(_ key: String) -> Int { Int(values[key] ?? "") ?? -1 }
    func double(_ key: String) -> Double { Double(values[key] ?? "") ?? 0 }
    var strokes: Int { int("strokes") }
    var markers: Int { int("markers") }
    var masked: Int { int("masked") }
    var scribbles: Int { int("scribbles") }
    var tool: String { values["tool"] ?? "" }
    var offset: String { values["offset"] ?? "" }
    var zoom: String { values["zoom"] ?? "" }
    var strokeActive: Bool { values["stroke"] == "true" }
  }

  private var app: XCUIApplication!
  private var canvas = CGRect.zero
  private var k: CGFloat = 1
  /// The middle of the notebook's canvas on screen (the readout's `centre=` is the
  /// canvas point under it).
  private var viewportCentre = CGPoint.zero

  override func setUp() {
    continueAfterFailure = false
    XCTAssertTrue(MultiTouch.available, "multi-touch synthesis is unavailable")
    XCUIDevice.shared.orientation = .portrait
  }

  private func launch(_ extra: [String] = [], infinite: Bool = false) throws {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_RESET", "1",
                           "-hnote.pencilSeen", "0"] + extra
    app.launch()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 15))
    app.buttons["new-notebook-button"].tap()
    if infinite {
      let toggle = app.descendants(matching: .any).matching(identifier: "infinite-toggle").firstMatch
      XCTAssertTrue(toggle.waitForExistence(timeout: 5))
      toggle.tap()
      expectation(for: NSPredicate(format: "value == %@", "on"), evaluatedWith: toggle)
      waitForExpectations(timeout: 2)
    }
    let create = app.buttons["create-button"]
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    create.tap()
    XCTAssertTrue(app.buttons["test-ink-button"].waitForExistence(timeout: 15))
    let element = app.descendants(matching: .any).matching(identifier: "hnote-canvas").firstMatch
    XCTAssertTrue(element.waitForExistence(timeout: 10))
    let r = try readout(where: { $0.values["policy"] == "anyInput" && $0.double("pageWidth") > 100 }, "the notebook takes finger ink")
    // Draw on the PAGE (at the paged fit it hangs from the tool bar and may be
    // shorter than the canvas): its rect from the readout, in screen points.
    let frame = element.frame
    viewportCentre = CGPoint(x: frame.midX, y: frame.midY)
    let viewportWidth = Double(r.values["viewport"]?.split(separator: "x").first ?? "") ?? Double(frame.width)
    let pageWidth = r.double("pageWidth")
    let pageHeight = pageWidth * 11 / 8.5
    canvas = CGRect(x: frame.minX + (viewportWidth - pageWidth) / 2 + r.double("pageDx"), y: frame.minY + r.double("pageTop"),
                    width: pageWidth, height: pageHeight).intersection(frame).insetBy(dx: 8, dy: 8)
    // Gesture sizes are written for a ~400pt-wide page.
    k = canvas.width / 400
  }

  // MARK: Helpers

  private var centre: CGPoint { CGPoint(x: canvas.midX, y: canvas.midY) }

  /// A horizontal finger stroke `width` long at `dy` from the centre.
  private func line(dy: CGFloat, width: CGFloat = 160) {
    MultiTouch.drag(from: CGPoint(x: centre.x - width / 2 * k, y: centre.y + dy * k),
                    to: CGPoint(x: centre.x + width / 2 * k, y: centre.y + dy * k), duration: 0.35, settle: 0.6)
  }

  /// A short handwritten-looking word: a wave ~110pt wide.
  private func word(at dy: CGFloat) {
    var f = MultiTouch.Finger(start: CGPoint(x: centre.x - 55 * k, y: centre.y + dy * k), lift: 0)
    for i in 1...11 {
      let x = centre.x - 55 * k + CGFloat(i) * 10 * k
      f.move(to: CGPoint(x: x, y: centre.y + (dy + (i % 2 == 0 ? -10 : 10)) * k), over: 0.06)
    }
    MultiTouch.perform([f], settle: 0.6)
  }

  /// A fast back-and-forth scribble over `dy` (8 passes ~130pt wide).
  private func scribble(at dy: CGFloat) {
    var f = MultiTouch.Finger(start: CGPoint(x: centre.x - 65 * k, y: centre.y + (dy - 12) * k), lift: 0)
    for i in 1...8 {
      let x = i % 2 == 1 ? centre.x + 65 * k : centre.x - 65 * k
      f.move(to: CGPoint(x: x, y: centre.y + (dy - 12 + CGFloat(i) * 3) * k), over: 0.05)
    }
    MultiTouch.perform([f], settle: 0.6)
  }

  /// A vertical eraser sweep through the centre column.
  private func sweep(from dy0: CGFloat, to dy1: CGFloat, dx: CGFloat = 0) {
    MultiTouch.drag(from: CGPoint(x: centre.x + dx * k, y: centre.y + dy0 * k),
                    to: CGPoint(x: centre.x + dx * k, y: centre.y + dy1 * k), duration: 0.3, settle: 0.8)
  }

  private func tapTool(_ name: String) {
    app.buttons["tool-\(name)"].revealInToolbarAndTap(app)
  }

  /// Undo / redo through the UI-test copies at the row's start (the real
  /// buttons sit at its far end, scrolled off a phone's width).
  private func tapToolbar(_ name: String) {
    app.buttons["test-\(name)-button"].revealInToolbarAndTap(app)
  }

  private func readout(where predicate: (Readout) -> Bool, _ what: String, timeout: TimeInterval = 8,
                       file: StaticString = #filePath, line: UInt = #line) throws -> Readout {
    let label = app.staticTexts["gesture-readout"]
    let deadline = Date().addingTimeInterval(timeout)
    var last: Readout?
    var previous: Readout?
    repeat {
      if label.exists, let r = Readout(label.label) {
        last = r
        if predicate(r), let p = previous, p.raw == r.raw { return r }
        previous = r
      }
      Thread.sleep(forTimeInterval: 0.4)
    } while Date() < deadline
    XCTFail("\(what) — last readout: \(last?.raw ?? "none")", file: file, line: line)
    throw NSError(domain: "EraserMatrix", code: 1, userInfo: [NSLocalizedDescriptionKey: what])
  }

  private func log(_ name: String, _ r: Readout) { NSLog("ERASER_MATRIX %@: %@", name, r.raw) }

  // MARK: Cases

  /// E1 + E5 (off) + E7 + E8 (off): the default stroke eraser is ravenh's
  /// sized whole-stroke eraser; one sweep across three strokes removes all three as ONE
  /// undo step; the eraser stays in hand (auto-return off by default);
  /// erasing never moves the document; scribbling with the setting off is ink.
  func testStrokeEraserSweepUndoAndDefaults() throws {
    try launch()
    // Scribble-to-erase is off by default: a scribble over a word is just ink.
    word(at: -150)
    var r = try readout(where: { $0.strokes == 1 }, "a word is one stroke")
    scribble(at: -150)
    r = try readout(where: { $0.strokes == 2 }, "with scribble-to-erase off (the default) a scribble is ink")
    XCTAssertEqual(r.scribbles, 0)

    for dy in [-40.0, 0.0, 40.0] { line(dy: dy) }
    r = try readout(where: { $0.strokes == 5 }, "three lines drawn")
    tapTool("eraser")
    r = try readout(where: { $0.tool == "stroke" }, "the default eraser is the sized whole-stroke eraser")
    let before = r
    sweep(from: -80, to: 80)
    r = try readout(where: { $0.strokes == 2 && !$0.strokeActive }, "one sweep removes the three lines it crosses (whole strokes)")
    log("stroke eraser sweep", r)
    XCTAssertEqual(r.offset, before.offset, "erasing did not move the document")
    XCTAssertEqual(r.zoom, before.zoom, "erasing did not zoom")
    XCTAssertEqual(r.tool, "stroke", "auto-return is off by default: the eraser stays in hand")
    tapToolbar("undo")
    r = try readout(where: { $0.strokes == 5 }, "one undo restores the whole sweep")
    tapToolbar("redo")
    r = try readout(where: { $0.strokes == 2 }, "redo erases them again")
    log("undo / redo", r)
  }

  /// The owner's report: the eraser erased only once the tip moved. A held,
  /// unmoving touch must have erased before it lifts; lifting makes it one undo.
  private func assertHeldTouchErasesAtTouchDown(infinite: Bool) throws {
    try launch(infinite: infinite)
    line(dy: 0, width: 80)
    var r = try readout(where: { $0.strokes == 1 }, "one line before the held eraser")
    tapTool("eraser")
    _ = try readout(where: { $0.tool == "stroke" }, "the whole-stroke eraser overlay")
    var held: Readout?
    var f = MultiTouch.Finger(start: centre, lift: 0)
    f.hold(until: 1.6)
    MultiTouch.perform([f], settle: 0.8, during: [(1.1, { held = Readout(self.app.staticTexts["gesture-readout"].label) })])
    XCTAssertEqual(held?.strokes, 0, "a held, unmoving eraser touch erases before it lifts: \(held?.raw ?? "none")")
    r = try readout(where: { $0.strokes == 0 && !$0.strokeActive }, "the erase stays after lift")
    log("held erase (infinite=\(infinite))", r)
    tapToolbar("undo")
    r = try readout(where: { $0.strokes == 1 }, "one undo restores the touch-down erase")
    // The next undo takes the line itself away: the erase was exactly one step.
    tapToolbar("undo")
    r = try readout(where: { $0.strokes == 0 }, "the touch-down erase was exactly one undo step")
  }

  func testWholeStrokeEraserErasesAtTouchDownOnAPage() throws { try assertHeldTouchErasesAtTouchDown(infinite: false) }
  func testWholeStrokeEraserErasesAtTouchDownOnTheInfiniteCanvas() throws { try assertHeldTouchErasesAtTouchDown(infinite: true) }

  func testWholeStrokeEraserTapErasesAtTouchDown() throws {
    try launch()
    line(dy: 0, width: 80)
    var r = try readout(where: { $0.strokes == 1 }, "one line before tap erase")
    tapTool("eraser")
    MultiTouch.perform([MultiTouch.Finger(start: centre, lift: 0.05)], settle: 0.6)
    r = try readout(where: { $0.strokes == 0 && !$0.strokeActive }, "tap alone erases the stroke")
    log("whole-stroke tap erase", r)
    tapToolbar("undo")
    r = try readout(where: { $0.strokes == 1 }, "one undo restores the tap erase")
    // The next undo takes the line itself away: the erase was exactly one step.
    tapToolbar("undo")
    r = try readout(where: { $0.strokes == 0 }, "the tap was exactly one undo step")
  }

  func testPartialEraserTapErasesAtTouchDown() throws {
    try launch(["-ravenh.eraser.mode", "partial", "-ravenh.eraser.size", "large"])
    line(dy: 0, width: 180)
    _ = try readout(where: { $0.strokes == 1 }, "one line before partial tap")
    tapTool("eraser")
    _ = try readout(where: { $0.tool == "bitmap" }, "the partial eraser")
    MultiTouch.perform([MultiTouch.Finger(start: centre, lift: 0.05)], settle: 0.6)
    var r = try readout(where: { ($0.strokes >= 2 || $0.masked >= 1) && !$0.strokeActive }, "tap alone partially cuts the stroke")
    log("partial tap erase", r)
    // Neither erased twice (PencilKit and the tap path) nor split into two undo steps.
    tapToolbar("undo")
    r = try readout(where: { $0.strokes == 1 && $0.masked == 0 }, "one undo restores the partial tap")
    // The next undo takes the line itself away: the erase was exactly one step.
    tapToolbar("undo")
    r = try readout(where: { $0.strokes == 0 }, "the partial tap was exactly one undo step")
  }

  /// Where a finger erases (`.anyInput`), a two-finger pinch with the eraser in
  /// hand still zooms, and the touch-down erase never takes the ink under a
  /// pinching finger.
  func testPinchWithTheEraserZoomsAndErasesNothing() throws {
    try launch()
    let d = 40 / sqrt(2) * 1.0
    MultiTouch.drag(from: CGPoint(x: centre.x - d - 60, y: centre.y - d), to: CGPoint(x: centre.x - d + 60, y: centre.y - d), duration: 0.35, settle: 0.6)
    let before = try readout(where: { $0.strokes == 1 }, "a line under the first pinching finger")
    tapTool("eraser")
    _ = try readout(where: { $0.tool == "stroke" }, "the whole-stroke eraser overlay")
    MultiTouch.pinch(at: centre, from: 80, to: 240)
    let r = try readout(where: { !$0.strokeActive && $0.double("zoom") > before.double("zoom") * 1.3 }, "a pinch with the eraser zooms", timeout: 10)
    log("pinch with eraser", r)
    XCTAssertEqual(r.strokes, 1, "a pinch never erases: \(r.raw)")
  }

  /// The pen is ABSOLUTE (owner, 2026-12-09): a line has the same width on the
  /// page at every zoom, so zoomed in it is wider on screen by the zoom. This
  /// asserts the RECORDED stroke (its median point size in page points, the
  /// readout's `inkPage`), never the tool width: PencilKit's `.pen` records about
  /// 3 canvas points whatever the tool, so only the page canvas owning the zoom
  /// (`HnotePageView.setViewport`) makes the stroke page-fixed. The same
  /// synthetic finger line (120 screen points, same speed) is drawn at the fit,
  /// zoomed in, and zoomed in again where the zoom range allows.
  private func assertRecordedPenWidthIsPageFixed(infinite: Bool) throws {
    try launch(infinite: infinite)
    line(dy: -60, width: 120)
    let fit = try readout(where: { $0.strokes == 1 && $0.double("inkScreen") > 0 }, "a line at the fit")
    MultiTouch.pinch(at: centre, from: 80, to: 240)
    let zoomed = try readout(where: { $0.double("zoom") > fit.double("zoom") * 1.5 && !$0.strokeActive }, "zoomed in", timeout: 10)
    XCTAssertEqual(zoomed.double("reloads"), fit.double("reloads"), "a zoom change must not re-set the drawing: \(zoomed.raw)")
    XCTAssertEqual(zoomed.double("canvasZoom"), zoomed.double("zoom"), accuracy: 0.01 * zoomed.double("zoom"), "the page canvas owns the zoom: \(zoomed.raw)")
    // The line drawn at the fit keeps its page width through the zoom (it is the newest stroke).
    XCTAssertEqual(zoomed.double("inkPage"), fit.double("inkPage"), accuracy: 0.01 * fit.double("inkPage"), "an old line keeps its page width: \(zoomed.raw)")
    line(dy: 0, width: 120)
    let r = try readout(where: { $0.strokes == 2 }, "a line zoomed in")
    log("recorded pen width fit (infinite=\(infinite))", fit)
    log("recorded pen width zoomed (infinite=\(infinite))", r)
    XCTAssertEqual(r.double("inkPage"), fit.double("inkPage"), accuracy: 0.06 * fit.double("inkPage"),
                   "the recorded page width is the same at two zooms: fit \(fit.raw) zoomed \(r.raw)")
    XCTAssertEqual(r.double("inkScreen") / fit.double("inkScreen"), r.double("zoom") / fit.double("zoom"),
                   accuracy: 0.06 * r.double("zoom") / fit.double("zoom"), "on screen the line scales with the zoom")
    XCTAssertEqual(r.double("reloads"), fit.double("reloads"), "writing at a zoom must not re-set the drawing: \(r.raw)")
    // A third zoom, where the range allows one.
    MultiTouch.pinch(at: centre, from: 80, to: 200)
    Thread.sleep(forTimeInterval: 1.5)
    let third = try readout(where: { !$0.strokeActive }, "settled after a second pinch", timeout: 10)
    if third.double("zoom") > r.double("zoom") * 1.2 {
      line(dy: 40, width: 120)
      let t = try readout(where: { $0.strokes == 3 }, "a line zoomed in again")
      log("recorded pen width zoomed again (infinite=\(infinite))", t)
      XCTAssertEqual(t.double("inkPage"), fit.double("inkPage"), accuracy: 0.06 * fit.double("inkPage"),
                     "the recorded page width is the same at three zooms: fit \(fit.raw) third \(t.raw)")
    }
  }

  /// RGBA bytes of a screenshot, with its points-to-pixels scale.
  private func rgba(_ image: UIImage) -> (data: [UInt8], width: Int, height: Int, scale: CGFloat)? {
    guard let cg = image.cgImage else { return nil }
    let w = cg.width, h = cg.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (data, w, h, CGFloat(w) / image.size.width)
  }

  /// Pixels inside `rect` (points) that differ from `before` — what a line drew
  /// there, whatever the ink colour (sampled every second pixel).
  private func changedPixels(from before: UIImage, to after: UIImage, in rect: CGRect) -> Int {
    guard let a = rgba(before), let b = rgba(after), a.width == b.width, a.height == b.height else { return 0 }
    let px = CGRect(x: rect.minX * a.scale, y: rect.minY * a.scale, width: rect.width * a.scale, height: rect.height * a.scale)
      .intersection(CGRect(x: 0, y: 0, width: a.width, height: a.height))
    var count = 0
    for y in stride(from: Int(px.minY), to: Int(px.maxY), by: 2) {
      for x in stride(from: Int(px.minX), to: Int(px.maxX), by: 2) {
        let i = (y * a.width + x) * 4
        let d = abs(Int(a.data[i]) - Int(b.data[i])) + abs(Int(a.data[i + 1]) - Int(b.data[i + 1])) + abs(Int(a.data[i + 2]) - Int(b.data[i + 2]))
        if d > 90 { count += 1 }
      }
    }
    return count
  }

  private func pair(_ value: String?) -> CGPoint {
    let parts = (value ?? "").split(separator: ",").compactMap { Double($0) }
    return parts.count == 2 ? CGPoint(x: parts[0], y: parts[1]) : .zero
  }

  /// PencilKit's content starts at (0, 0); the infinite canvas holds its drawing
  /// translated by an anchor so ink at NEGATIVE canvas coordinates is recorded
  /// (it was dropped whole). With the canvas origin panned to the middle of the
  /// screen, four lines — wholly negative, crossing x = 0, crossing y = 0 and
  /// positive — are all recorded, start where they were drawn in stored
  /// coordinates, and have the same page width; none of them re-sets the drawing.
  func testInkAtNegativeCanvasCoordinatesIsRecorded() throws {
    try launch(infinite: true)
    // Blue ink: the default first swatch is near-white (#F3F3F3), which differs from the
    // test's white page by ~36 in summed RGB — under the 90 threshold, so a drawn white
    // line counted as 0 changed pixels.
    app.buttons.matching(identifier: "color-swatch").matching(NSPredicate(format: "label == 'blue'")).firstMatch.revealInToolbarAndTap(app)
    let start = try readout(where: { $0.strokes == 0 && $0.double("zoom") > 0 }, "the empty infinite canvas")
    let c = pair(start.values["centre"])
    let zoom0 = start.double("zoom")
    // Content moves right/down by the canvas point under the middle: the origin ends up there.
    // The fingers stop and hold before they lift, so the pan ends without a fling
    // (a quick two-finger drag decelerated the origin off screen, ~2.5× the drag).
    func panFinger(_ dx: CGFloat) -> MultiTouch.Finger {
      let start = CGPoint(x: viewportCentre.x + dx, y: viewportCentre.y)
      var finger = MultiTouch.Finger(start: start, lift: 0)
      finger.move(to: CGPoint(x: start.x + c.x * zoom0, y: start.y + c.y * zoom0), over: 0.8)
      finger.hold(until: 1.2)
      return finger
    }
    MultiTouch.perform([panFinger(-30), panFinger(30)], settle: 1.0)
    let panned = try readout(where: { !$0.strokeActive && $0.strokes == 0 }, "panned to the canvas origin")
    let p = pair(panned.values["centre"])
    XCTAssertTrue(abs(p.x) < 120 && abs(p.y) < 200, "the canvas origin is on screen before drawing: \(panned.raw)")
    let zoom = panned.double("zoom")
    func screen(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      CGPoint(x: viewportCentre.x + (x - p.x) * zoom, y: viewportCentre.y + (y - p.y) * zoom)
    }
    // Each line, on screen, so its pixels can be checked: RECORDED is not DRAWN (the
    // first anchor-less build recorded nothing and, on upgrade, drew nothing).
    var lineRects: [(name: String, rect: CGRect)] = []
    func draw(_ name: String, _ a: CGPoint, _ b: CGPoint) {
      let sa = screen(a.x, a.y), sb = screen(b.x, b.y)
      lineRects.append((name, CGRect(x: min(sa.x, sb.x) - 14, y: min(sa.y, sb.y) - 14, width: abs(sa.x - sb.x) + 28, height: abs(sa.y - sb.y) + 28)))
      MultiTouch.drag(from: sa, to: sb, duration: 0.35, settle: 0.6)
    }
    let emptyCanvas = app.screenshot().image
    let reloads = panned.double("reloads")
    draw("negative", CGPoint(x: -150, y: -120), CGPoint(x: -30, y: -120))
    let neg = try readout(where: { $0.strokes == 1 && !$0.strokeActive }, "a line wholly at negative coordinates is recorded")
    let negDrawn = changedPixels(from: emptyCanvas, to: app.screenshot().image, in: lineRects[0].rect)
    log("negative-coordinate ink: negative line changed pixels \(negDrawn)", neg)
    XCTAssertGreaterThan(negDrawn, 150, "the wholly negative line is DRAWN on screen")
    draw("crossing x", CGPoint(x: -60, y: 40), CGPoint(x: 60, y: 40))
    let crossX = try readout(where: { $0.strokes == 2 && !$0.strokeActive }, "a line crossing x = 0 is recorded whole")
    draw("crossing y", CGPoint(x: 60, y: -60), CGPoint(x: 60, y: 60))
    let crossY = try readout(where: { $0.strokes == 3 && !$0.strokeActive }, "a line crossing y = 0 is recorded whole")
    draw("positive", CGPoint(x: 30, y: 100), CGPoint(x: 150, y: 100))
    let positive = try readout(where: { $0.strokes == 4 && !$0.strokeActive }, "a positive line is recorded")
    let drawnEnd = app.screenshot().image
    for (name, rect) in lineRects {
      let drawn = changedPixels(from: emptyCanvas, to: drawnEnd, in: rect)
      log("negative-coordinate ink: \(name) line changed pixels \(drawn)", positive)
      XCTAssertGreaterThan(drawn, 150, "the \(name) line is DRAWN on screen at its own position, all four together")
    }
    for (name, r) in [("negative", neg), ("crossing x", crossX), ("crossing y", crossY), ("positive", positive)] {
      log("negative-coordinate ink: \(name)", r)
      XCTAssertEqual(r.double("inkPage"), positive.double("inkPage"), accuracy: 0.06 * positive.double("inkPage"), "\(name): the same recorded page width as the positive line: \(r.raw)")
    }
    // Where each started, in stored coordinates (±15 pt for the finger and the pan's rounding).
    let n = pair(neg.values["inkAt"]), x = pair(crossX.values["inkAt"]), y = pair(crossY.values["inkAt"]), q = pair(positive.values["inkAt"])
    XCTAssertTrue(n.x < -100 && n.y < -90, "wholly negative line starts at about (-150, -120): \(neg.raw)")
    XCTAssertTrue(x.x < -30 && x.y > 20, "line crossing x = 0 starts at about (-60, 40): \(crossX.raw)")
    XCTAssertTrue(y.x > 40 && y.y < -30, "line crossing y = 0 starts at about (60, -60): \(crossY.raw)")
    XCTAssertTrue(q.x > 10 && q.y > 80, "positive line starts at about (30, 100): \(positive.raw)")
    XCTAssertEqual(positive.double("reloads"), reloads, "drawing at negative coordinates must not re-set the drawing: \(positive.raw)")
  }

  /// A zoom no longer re-sets any drawing, and PencilKit reports no finished render
  /// for it: the frozen post-pinch snapshot is held `zoomOnlyCoverHold` (0.3 s) and
  /// faded, not the 1.5 s `sharpenTimeout` (`zoomCover=` in the readout is its opacity).
  func testThePinchCoverIsGoneWithinAFewFrames() throws {
    try launch()
    line(dy: -60, width: 120)
    let before = try readout(where: { $0.strokes == 1 && $0.double("inkScreen") > 0 }, "a line at the fit")
    MultiTouch.pinch(at: centre, from: 80, to: 240, settle: 0.05)
    let after = try readout(where: { $0.double("zoom") > before.double("zoom") * 1.5 && $0.double("zoomCover") == 0 && $0.double("sharpenMs") > 0 && !$0.strokeActive },
                            "zoomed in with the cover gone", timeout: 3)
    // (The speed is asserted on `sharpenMs` below: each readout query stalls the app
    // ~1.3 s on the simulator, so a 0.9 s window to see two equal readouts was flaky.)
    // A hold too short faded the snapshot into half-drawn tiles (≈16 bad frames per
    // zoom-out at 3000 strokes at 50 ms; none at 300 ms, by frame counting): the cover
    // stayed at least ~a quarter second and was not dropped by the 1.5 s timeout.
    XCTAssertGreaterThanOrEqual(after.double("sharpenMs"), 250, "the cover stays long enough to hide PencilKit's re-tile: \(after.raw)")
    XCTAssertLessThan(after.double("sharpenMs"), 800, "and is not the 1.5 s timeout: \(after.raw)")
    XCTAssertEqual(after.double("sharpenTimeouts"), 0, "no cover was dropped by the timeout: \(after.raw)")
    log("pinch cover gone", after)
  }

  func testRecordedPenWidthIsPageFixedOnAPage() throws { try assertRecordedPenWidthIsPageFixed(infinite: false) }
  func testRecordedPenWidthIsPageFixedOnTheInfiniteCanvas() throws { try assertRecordedPenWidthIsPageFixed(infinite: true) }

  /// The eraser is ABSOLUTE too: a tap takes the same PAGE area at two zooms.
  /// Three short lines 0, 10 and 20 page points below the tap; the medium tip
  /// (28 page points across) takes the first two, never the third.
  private func eraseThreeLines(zoom: Double, at c: CGPoint, _ what: String, penInHand: Bool) throws {
    if !penInHand { tapTool("pen") }
    let before = try readout(where: { $0.tool != "stroke" && !$0.strokeActive }, "pen before \(what)").strokes
    for page in [0.0, 10.0, 20.0] {
      let y = c.y + CGFloat(page * zoom)
      MultiTouch.drag(from: CGPoint(x: c.x - 30, y: y), to: CGPoint(x: c.x + 30, y: y), duration: 0.3, settle: 0.5)
    }
    _ = try readout(where: { $0.strokes == before + 3 }, "three lines \(what)")
    tapTool("eraser")
    _ = try readout(where: { $0.tool == "stroke" }, "the whole-stroke eraser \(what)")
    MultiTouch.perform([MultiTouch.Finger(start: c, lift: 0.05)], settle: 0.6)
    let r = try readout(where: { !$0.strokeActive && $0.strokes <= before + 2 }, "the tap erases \(what)")
    log("absolute eraser \(what)", r)
    XCTAssertEqual(r.strokes, before + 1, "the tap takes the lines 0 and 10 page points away and leaves the one 20 away (\(what)): \(r.raw)")
  }

  func testEraserIsAbsoluteAtTwoZooms() throws {
    try launch(["-ravenh.eraser.size", "medium"])
    let fit = try readout(where: { $0.double("zoom") > 0 }, "the fit")
    try eraseThreeLines(zoom: fit.double("zoom"), at: CGPoint(x: centre.x, y: centre.y - 60 * k), "at the fit", penInHand: true)
    MultiTouch.pinch(at: centre, from: 80, to: 240)
    let zoomed = try readout(where: { $0.double("zoom") > fit.double("zoom") * 1.5 && !$0.strokeActive }, "zoomed in", timeout: 10)
    let frame = app.descendants(matching: .any).matching(identifier: "hnote-canvas").firstMatch.frame
    try eraseThreeLines(zoom: zoomed.double("zoom"), at: CGPoint(x: frame.midX, y: frame.midY - 40), "zoomed in \(zoomed.zoom)", penInHand: false)
  }

  /// E3: the partial eraser (PencilKit's fixed-width bitmap eraser) takes a
  /// bite out of a stroke instead of removing it.
  func testPartialEraserErasesOnlyUnderTheTip() throws {
    try launch(["-ravenh.eraser.mode", "partial", "-ravenh.eraser.size", "large"])
    line(dy: 0, width: 240)
    var r = try readout(where: { $0.strokes == 1 }, "one long line")
    tapTool("eraser")
    r = try readout(where: { $0.tool == "bitmap" }, "the partial eraser is PencilKit's bitmap eraser")
    sweep(from: -60, to: 60)
    // PencilKit either splits the stroke or masks it; either way it is not gone.
    r = try readout(where: { ($0.strokes >= 2 || $0.masked >= 1) && $0.strokes >= 1 && !$0.strokeActive }, "the partial eraser cuts the line, which survives either side")
    log("partial eraser", r)
  }

  /// The eraser has a size (owner, 2026-11-18): a sweep 16 screen points past
  /// the end of a line misses it with the small tip (radius 8.5) and takes it
  /// with the large one (radius 24). Both modes.
  func testEraserSizeDecidesWhatTheTipReaches() throws {
    for mode in ["stroke", "partial"] {
      try launch(["-ravenh.eraser.mode", mode, "-ravenh.eraser.size", "small"])
      line(dy: 0)
      var r = try readout(where: { $0.strokes == 1 }, "\(mode): a line")
      tapTool("eraser")
      let past = 80 + 16 / k
      sweep(from: -50, to: 50, dx: past)
      r = try readout(where: { $0.strokes == 1 && $0.masked == 0 && !$0.strokeActive }, "\(mode): the small tip misses the line's end")
      app.terminate()
      try launch(["-ravenh.eraser.mode", mode, "-ravenh.eraser.size", "large"])
      line(dy: 0)
      r = try readout(where: { $0.strokes == 1 }, "\(mode): a line")
      tapTool("eraser")
      sweep(from: -50, to: 50, dx: past)
      r = try readout(where: { ($0.strokes == 0 || $0.masked >= 1) && !$0.strokeActive }, "\(mode): the large tip reaches the line's end")
      log("eraser size \(mode)", r)
      app.terminate()
    }
  }

  /// E5 (on): with auto-return on, lifting the eraser goes back to the
  /// previous tool (the pen).
  func testAutoReturnGoesBackToThePreviousTool() throws {
    try launch(["-ravenh.autoReturn", "1"])
    line(dy: 0)
    _ = try readout(where: { $0.strokes == 1 }, "a line")
    tapTool("eraser")
    _ = try readout(where: { $0.tool == "stroke" }, "eraser in hand")
    sweep(from: -60, to: 60)
    let r = try readout(where: { $0.strokes == 0 && $0.tool == "pen" }, "after the erase the pen is back in hand")
    log("auto-return", r)
  }

  /// Undo puts back an earlier version of the drawing; the next real stroke
  /// must not merge into it and bring the undone stroke back (PencilKit did,
  /// once the zoom stopped re-making the drawing on every bake).
  func testAStrokeAfterAnUndoDoesNotBringTheUndoneStrokeBack() throws {
    try launch()
    line(dy: -60)
    line(dy: -20)
    _ = try readout(where: { $0.strokes == 2 }, "two lines")
    tapToolbar("undo")
    _ = try readout(where: { $0.strokes == 1 }, "undo takes the second line")
    line(dy: 40)
    let r = try readout(where: { $0.strokes >= 2 && !$0.strokeActive }, "a line after the undo")
    XCTAssertEqual(r.strokes, 2, "the undone line stayed undone: \(r.raw)")
  }

  /// Writing right after a pinch release: the frozen post-zoom snapshot must not
  /// sit over the ink being written (PencilKit reports no finished render after a
  /// canvas zoom change, so the cover would stay for its whole timeout).
  func testWritingRightAfterAPinchIsNotHiddenByTheZoomCover() throws {
    try launch()
    line(dy: -60)
    _ = try readout(where: { $0.strokes == 1 }, "a line, so the release waits for a re-render")
    MultiTouch.pinch(at: centre, from: 80, to: 160, settle: 0.15)
    var finger = MultiTouch.Finger(start: CGPoint(x: centre.x - 50 * k, y: centre.y + 40 * k), lift: 0)
    finger.move(to: CGPoint(x: centre.x + 50 * k, y: centre.y + 40 * k), over: 0.3)
    finger.hold(until: 1.0)
    var during = ""
    MultiTouch.perform([finger], settle: 0.3, during: [(0.6, { during = self.app.staticTexts["gesture-readout"].label })])
    let r = try XCTUnwrap(Readout(during), "no readout mid-stroke")
    XCTAssertTrue(r.strokeActive, "the readout was not taken mid-stroke: \(r.raw)")
    XCTAssertEqual(r.double("zoomCover"), 0, "the zoom cover hides the stroke being written: \(r.raw)")
  }

  /// E8: scribble-to-erase on: a scribble over a word removes both; a
  /// scribble over empty paper stays as ink; one undo restores the word.
  func testScribbleToErase() throws {
    try launch(["-ravenh.scribbleToErase", "1"])
    word(at: 0)
    var r = try readout(where: { $0.strokes == 1 }, "a word")
    scribble(at: 0)
    r = try readout(where: { $0.strokes == 0 && $0.scribbles == 1 }, "the scribble erased the word and itself")
    log("scribble erase", r)
    tapToolbar("undo")
    r = try readout(where: { $0.strokes == 1 }, "one undo brings the word back (without the scribble)")
    scribble(at: -170)
    r = try readout(where: { $0.strokes == 2 && $0.scribbles == 1 }, "a scribble over nothing is kept as ink")
  }
}
