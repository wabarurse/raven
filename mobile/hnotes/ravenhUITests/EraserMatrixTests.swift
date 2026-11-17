import XCTest

/// The plan's new matrix cases (`.claude/plans/2026-11-17-ravenh-goodnotes-feel.md`
/// §5, E1–E8), on the real app with real touches. The simulator has no Apple
/// Pencil, so these run under `.anyInput` (`-hnote.pencilSeen 0`: a finger
/// inks, exactly as on an iPhone or a Pencil-less iPad) — the finger then
/// drives PencilKit's own `PKEraserTool` and ravenh's filtered eraser through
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

  override func setUp() {
    continueAfterFailure = false
    XCTAssertTrue(MultiTouch.available, "multi-touch synthesis is unavailable")
    XCUIDevice.shared.orientation = .portrait
  }

  private func launch(_ extra: [String] = []) throws {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_RESET", "1",
                           "-hnote.pencilSeen", "0"] + extra
    app.launch()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 15))
    app.buttons["new-notebook-button"].tap()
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
    let button = app.buttons["tool-\(name)"]
    XCTAssertTrue(button.waitForExistence(timeout: 5), "tool \(name)")
    button.tap()
  }

  /// Undo / redo through the UI-test copies at the row's start (the real
  /// buttons sit at its far end, scrolled off a phone's width).
  private func tapToolbar(_ name: String) {
    let button = app.buttons["test-\(name)-button"]
    XCTAssertTrue(button.waitForExistence(timeout: 5), name)
    button.tap()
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

  /// E1 + E5 (off) + E7 + E8 (off): the default stroke eraser is PencilKit's
  /// vector eraser; one sweep across three strokes removes all three as ONE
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
    r = try readout(where: { $0.tool == "vector" }, "the default eraser is PencilKit's vector (whole-stroke) eraser")
    let before = r
    sweep(from: -80, to: 80)
    r = try readout(where: { $0.strokes == 2 && !$0.strokeActive }, "one sweep removes the three lines it crosses (whole strokes)")
    log("stroke eraser sweep", r)
    XCTAssertEqual(r.offset, before.offset, "erasing did not move the document")
    XCTAssertEqual(r.zoom, before.zoom, "erasing did not zoom")
    XCTAssertEqual(r.tool, "vector", "auto-return is off by default: the eraser stays in hand")
    tapToolbar("undo")
    r = try readout(where: { $0.strokes == 5 }, "one undo restores the whole sweep")
    tapToolbar("redo")
    r = try readout(where: { $0.strokes == 2 }, "redo erases them again")
    log("undo / redo", r)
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

  /// D5 + E4: the highlighter is its own tool; the highlighter-only eraser
  /// (ravenh's filtered eraser) removes the highlight and leaves the pen ink.
  func testHighlighterToolAndHighlighterOnlyEraser() throws {
    try launch(["-ravenh.eraser.filter", "highlighterOnly"])
    line(dy: 0)
    var r = try readout(where: { $0.strokes == 1 && $0.markers == 0 && $0.tool == "pen" }, "a pen line")
    tapTool("highlighter")
    r = try readout(where: { $0.tool == "marker" }, "the highlighter tool inks with the marker")
    line(dy: 8)
    r = try readout(where: { $0.strokes == 2 && $0.markers == 1 }, "a highlighter stroke over the pen line")
    tapTool("eraser")
    r = try readout(where: { $0.tool == "filtered-highlighterOnly" }, "a filtered eraser is ravenh's own")
    sweep(from: -60, to: 60)
    r = try readout(where: { $0.markers == 0 && !$0.strokeActive }, "the highlighter-only eraser removes the highlight")
    XCTAssertEqual(r.strokes, 1, "the pen line under it survives: \(r.raw)")
    log("highlighter-only eraser", r)
    tapToolbar("undo")
    r = try readout(where: { $0.markers == 1 && $0.strokes == 2 }, "undo brings the highlight back")
  }

  /// E5 (on): with auto-return on, lifting the eraser goes back to the
  /// previous tool (here the highlighter).
  func testAutoReturnGoesBackToThePreviousTool() throws {
    try launch(["-ravenh.autoReturn", "1"])
    line(dy: 0)
    _ = try readout(where: { $0.strokes == 1 }, "a line")
    tapTool("highlighter")
    _ = try readout(where: { $0.tool == "marker" }, "highlighter in hand")
    tapTool("eraser")
    _ = try readout(where: { $0.tool == "vector" }, "eraser in hand")
    sweep(from: -60, to: 60)
    let r = try readout(where: { $0.strokes == 0 && $0.tool == "marker" }, "after the erase the highlighter is back in hand")
    log("auto-return", r)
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
