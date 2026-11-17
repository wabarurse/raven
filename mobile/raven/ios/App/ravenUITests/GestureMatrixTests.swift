import XCTest

/// The gesture regression matrix for the Capacitor app — the same matrix as
/// `mobile/hnotes/ravenhUITests/GestureMatrixTests.swift` (the canvas code is
/// byte-identical; keep the two in step) driven through the web UI: real
/// touches on the simulator against a paged notebook and an infinite note,
/// with the canvas pencil-only (the iPad + Pencil case, forced through the
/// persisted `hnote.pencilSeen` flag). The simulator has no Pencil, so "ink
/// still lands" uses the test-ink hook and "while a stroke is in progress"
/// plays PencilKit's `canvasViewDidBeginUsingTool` for four seconds (the
/// hold hook); both, and the `gesture-readout` label, are the native strip
/// `HnoteCanvasPlugin` lays over the canvas under `-RAVENH_UI_TEST 1`.
/// `-RAVEN_TEST_API_URL` pins the API to a closed loopback port, so no request
/// leaves the machine. Fingers are synthesized by `MultiTouch`.
final class GestureMatrixTests: XCTestCase {
  struct Readout {
    var offset = CGPoint.zero
    var zoom = 1.0
    /// The canvas point under the viewport's centre, natural units.
    var centre = CGPoint.zero
    var content = CGSize.zero
    var pages = 0
    var active = 0
    var strokes = 0
    var pageDx = 0.0
    var pageWidth = 0.0
    var viewport = CGSize.zero
    var policy = ""
    var drawing = ""
    var strokeActive = false
    /// How often UIKit asked the scroll view whether its pan / pinch must wait
    /// for PencilKit's drawing recognizer and was told yes (`rqf=`).
    var failureRequirements = 0
    /// Apple Pencil contact as the ground view knows it (`pencil=`; the hold
    /// hook plays it on the simulator) and the tool the web side last sent.
    var pencil = false
    var tool = ""
    var raw = ""

    init?(_ label: String) {
      guard label.contains("offset=") else { return nil }
      raw = label
      for part in label.split(separator: " ") {
        let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
        guard kv.count == 2 else { continue }
        let (key, value) = (kv[0], kv[1])
        func pair(_ sep: Character) -> (Double, Double)? {
          let p = value.split(separator: sep).compactMap { Double($0) }
          return p.count == 2 ? (p[0], p[1]) : nil
        }
        switch key {
        case "offset": if let p = pair(",") { offset = CGPoint(x: p.0, y: p.1) }
        case "zoom": zoom = Double(value) ?? zoom
        case "centre": if let p = pair(",") { centre = CGPoint(x: p.0, y: p.1) }
        case "content": if let p = pair("x") { content = CGSize(width: p.0, height: p.1) }
        case "pages": pages = Int(value) ?? pages
        case "active": active = Int(value) ?? active
        case "strokes": strokes = Int(value) ?? strokes
        case "pageDx": pageDx = Double(value) ?? pageDx
        case "pageWidth": pageWidth = Double(value) ?? pageWidth
        case "viewport": if let p = pair("x") { viewport = CGSize(width: p.0, height: p.1) }
        case "policy": policy = value
        case "drawing": drawing = value
        case "stroke": strokeActive = value == "true"
        case "rqf": failureRequirements = Int(value) ?? failureRequirements
        case "pencil": pencil = value == "true"
        case "tool": tool = value
        default: break
        }
      }
    }
  }

  private var app: XCUIApplication!
  private var canvas = CGRect.zero
  /// Gesture sizes relative to a 700pt canvas (1 on an iPad, ~0.55 on a phone),
  /// so every finger stays on the canvas whatever the simulator.
  private var k: CGFloat = 1
  private var step = 0

  override func setUp() {
    continueAfterFailure = false
    XCTAssertTrue(MultiTouch.available, "multi-touch synthesis is unavailable: the matrix cannot run")
  }

  func testPagedNotebookGestureMatrix() throws { try runMatrix(infinite: false) }
  func testInfiniteNoteGestureMatrix() throws { try runMatrix(infinite: true) }
  func testAnyInputFingerInksTwoFingersPanPinchZooms() throws { try runAnyInputMatrix() }
  func testPalmWhilePencilDownIsIgnored() throws { try runPalmWhilePencilDown() }

  /// `-hnote.pencilSeen 1`: an Apple Pencil has been seen → `.pencilOnly`, one
  /// finger pans; `0`: never seen (an iPhone, a Pencil-less iPad) → `.anyInput`,
  /// one finger inks and two pan. (The launch-argument domain outranks what an
  /// earlier run may have persisted.)
  private func launch(pencilSeen: Bool) {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-hnote.pencilSeen", pencilSeen ? "1" : "0", "-RAVENH_GESTURE_LOG", "1"]
    app.launch()
  }

  // MARK: - The matrix

  private func runMatrix(infinite: Bool) throws {
    launch(pencilSeen: true)
    try createNotebook(infinite: infinite)

    var r = try readout(where: { $0.policy == "pencilOnly" && $0.pages == 1 }, "the new notebook is pencil-only (an Apple Pencil has been seen)")
    XCTAssertFalse(r.strokeActive)
    XCTAssertEqual(r.strokes, 0)
    try inkLands(&r, "on the fresh page")

    // Pinch out: zooms in. (`s`: the widest finger spread that fits the canvas
    // — UIKit's pinch begins a little after the fingers start moving and
    // scales from there, so a small spread zooms proportionally less. Every
    // zoom assertion is relative to the zoom before the gesture.)
    let centre = CGPoint(x: canvas.midX, y: canvas.midY)
    let s = min(420, 0.8 * min(canvas.width, canvas.height))
    var before = r
    MultiTouch.pinch(at: centre, from: 0.48 * s, to: s)
    r = try readout(where: { $0.zoom > before.zoom * 1.3 && !$0.strokeActive }, "pinch out zooms in (was \(before.zoom))")
    log("pinch out", r)
    try inkLands(&r, "after pinching out")
    // Room to pan on both axes for the drags below (a page on a tall phone is
    // shorter than the viewport until it is zoomed in a good way).
    for _ in 0..<3 where r.content.height < r.viewport.height + 200 * k || r.content.width < r.viewport.width + 200 * k {
      before = r
      MultiTouch.pinch(at: centre, from: 0.48 * s, to: s)
      r = try readout(where: { $0.zoom > before.zoom * 1.2 }, "another pinch out zooms in further (was \(before.zoom))")
      log("pinch out again", r)
    }
    XCTAssertTrue(r.content.height >= r.viewport.height + 200 * k && r.content.width >= r.viewport.width + 200 * k, "the zoomed-in document overflows the viewport on both axes: \(r.raw)")

    // One-finger drag up: the content follows the finger.
    before = r
    MultiTouch.drag(from: CGPoint(x: centre.x, y: centre.y + 160 * k), to: CGPoint(x: centre.x, y: centre.y - 160 * k))
    r = try readout(where: { $0.centre.y > before.centre.y + 80 * k / before.zoom }, "a one-finger drag up moves the content up (centre.y was \(before.centre.y) at zoom \(before.zoom))")
    log("one-finger drag", r)
    try inkLands(&r, "after a one-finger drag")

    // One-finger drag left: zoomed in, the page is wider than the viewport.
    before = r
    MultiTouch.drag(from: CGPoint(x: centre.x + 140 * k, y: centre.y), to: CGPoint(x: centre.x - 140 * k, y: centre.y))
    r = try readout(where: { $0.centre.x > before.centre.x + 70 * k / before.zoom }, "a one-finger drag left moves the content left (centre.x was \(before.centre.x) at zoom \(before.zoom))")

    // Two-finger drag down: moves too (no Pencil around to confuse it with a stroke).
    before = r
    MultiTouch.twoFingerDrag(from: centre, by: CGVector(dx: 0, dy: 140 * k))
    r = try readout(where: { $0.centre.y < before.centre.y - 60 * k / before.zoom }, "a two-finger drag down moves the content down (centre.y was \(before.centre.y) at zoom \(before.zoom))")
    log("two-finger drag", r)
    try inkLands(&r, "after a two-finger drag")

    // While PencilKit reports a stroke in progress: a finger drag and a pinch
    // move nothing; the moment it ends, a drag moves the content again.
    before = r
    app.buttons["test-hold-stroke-button"].tap()
    let holdStarted = Date()
    r = try readout(where: { $0.strokeActive }, "the hold hook plays PencilKit's stroke-in-progress")
    MultiTouch.drag(from: CGPoint(x: centre.x, y: centre.y + 120 * k), to: CGPoint(x: centre.x, y: centre.y - 120 * k), settle: 0.3)
    MultiTouch.pinch(at: centre, from: 0.48 * s, to: 0.76 * s, settle: 0.3)
    // (The hold lasts four seconds; the two gestures are played well inside it.)
    XCTAssertLessThan(Date().timeIntervalSince(holdStarted), 3.5, "the finger gestures were played while the stroke was in progress")
    r = try readout(where: { _ in true }, "readout during the stroke")
    XCTAssertEqual(r.offset.x, before.offset.x, accuracy: 1, "a finger drag during a stroke did not pan (x)")
    XCTAssertEqual(r.offset.y, before.offset.y, accuracy: 1, "a finger drag during a stroke did not pan (y)")
    XCTAssertEqual(r.centre.y, before.centre.y, accuracy: 1, "a finger drag during a stroke did not move the window either")
    XCTAssertEqual(r.zoom, before.zoom, accuracy: 0.001, "a pinch during a stroke did not zoom")
    log("during stroke", r)
    r = try readout(where: { !$0.strokeActive }, "the held stroke ends")
    XCTAssertEqual(r.centre.y, before.centre.y, accuracy: 1, "nothing moved when the stroke ended")
    XCTAssertEqual(r.zoom, before.zoom, accuracy: 0.001, "no deferred zoom crept in when the stroke ended")
    before = r
    MultiTouch.drag(from: CGPoint(x: centre.x, y: centre.y + 120 * k), to: CGPoint(x: centre.x, y: centre.y - 120 * k))
    r = try readout(where: { $0.centre.y > before.centre.y + 60 * k / before.zoom }, "right after the stroke a one-finger drag moves the content again (centre.y was \(before.centre.y) at zoom \(before.zoom))")
    log("after stroke", r)
    try inkLands(&r, "after the stroke")

    // Pinch, then drag without lifting: the pinch zooms about the viewport's
    // centre (the canvas point under it stays put), then the drag part (up)
    // moves that point by the drag distance at the new zoom. `centre` rather
    // than the offset: an infinite note's window may slide or re-place on the bake.
    before = r
    MultiTouch.pinchThenDrag(at: centre, from: 0.48 * s, to: 0.95 * s, drag: CGVector(dx: 0, dy: -160 * k))
    r = try readout(where: { $0.zoom > before.zoom * 1.25 }, "the pinch part of pinch-then-drag zooms (was \(before.zoom))")
    XCTAssertGreaterThan(r.centre.y - before.centre.y, 80 * k / r.zoom, "the drag part of pinch-then-drag pans up (centre.y \(before.centre.y) → \(r.centre.y) at zoom \(r.zoom))")
    log("pinch then drag", r)
    try inkLands(&r, "after pinch-then-drag")

    // Drag, then pinch in without lifting: pans down (the point under the
    // centre moves up the canvas), then zooms out about it.
    before = r
    MultiTouch.dragThenPinch(at: centre, drag: CGVector(dx: 0, dy: 160 * k), from: 0.95 * s, to: 0.52 * s)
    r = try readout(where: { $0.zoom < before.zoom * 0.85 }, "the pinch part of drag-then-pinch zooms out (was \(before.zoom))")
    XCTAssertLessThan(r.centre.y - before.centre.y, -80 * k / before.zoom, "the drag part of drag-then-pinch pans down (centre.y \(before.centre.y) → \(r.centre.y) at zoom \(before.zoom))")
    log("drag then pinch", r)
    try inkLands(&r, "after drag-then-pinch")

    // Pinch in past fit: zooms out and (paged) the page stays centred — #95.
    before = r
    MultiTouch.pinch(at: centre, from: s, to: 0.33 * s)
    r = try readout(where: { $0.zoom < before.zoom * 0.6 }, "pinch in zooms out (was \(before.zoom))")
    if !infinite {
      r = try readout(where: { $0.pageWidth <= $0.viewport.width && abs($0.pageDx) < 2 }, "the zoomed-out page is centred in the viewport (#95): \(r.raw)")
    }
    log("pinch in", r)
    try inkLands(&r, "after pinching in")

    // A drag after the pinch: the paged document springs back to centre (the
    // page fits), the infinite canvas keeps the new position.
    before = r
    MultiTouch.drag(from: CGPoint(x: centre.x, y: centre.y + 100 * k), to: CGPoint(x: centre.x, y: centre.y - 60 * k), settle: 1.5)
    r = try settledReadout("after the post-pinch drag")
    if infinite {
      // (`centre`, not the offset: the window may re-place itself around the new position.)
      XCTAssertGreaterThan(r.centre.y, before.centre.y + 60 * k / before.zoom, "a drag after the pinch pans the infinite canvas: \(r.raw)")
    } else {
      XCTAssertLessThan(abs(r.pageDx), 2, "the page is still centred after a drag at a zoom where it fits: \(r.raw)")
    }
    log("drag after pinch", r)

    if !infinite {
      // Pull-to-add: a firm rubber-band pull past the bottom of the last page,
      // released there, adds a page.
      before = r
      MultiTouch.drag(from: CGPoint(x: centre.x, y: canvas.maxY - 80), to: CGPoint(x: centre.x, y: canvas.minY + 120), duration: 0.6, settle: 1.5)
      // (Settled: on a short viewport both pages fit at this zoom, and the
      // #95 centring may hand `active` back to the first page after the add.)
      r = try readout(where: { $0.pages == 2 }, "pull-to-add adds a second page (had \(before.pages))")
      log("pull to add", r)
      try inkLands(&r, "after pull-to-add (on the active page)")
    } else {
      XCTAssertEqual(r.pages, 1, "an infinite note stays one canvas")
    }

    app.buttons["back to handwritten notes"].tap()
    XCTAssertTrue(app.buttons["+ new"].waitForExistence(timeout: 10))
  }

  // MARK: - The `.anyInput` case (review of #99)

  /// No Pencil ever seen (an iPhone, a Pencil-less iPad): PencilKit's own model
  /// applies — one finger inks, two fingers pan, a pinch zooms — and, since the
  /// one finger reaches both the drawing recognizer and the document pan, UIKit
  /// really consults the lazy failure requirement (`rqf` moves). An infinite
  /// note, so the two-finger pan has room in every direction.
  private func runAnyInputMatrix() throws {
    launch(pencilSeen: false)
    try createNotebook(infinite: true)

    var r = try readout(where: { $0.policy == "anyInput" && $0.pages == 1 }, "the new note takes any input (no Apple Pencil has been seen)")
    XCTAssertFalse(r.strokeActive)
    XCTAssertEqual(r.strokes, 0)
    let start = r
    let centre = CGPoint(x: canvas.midX, y: canvas.midY)
    let s = min(420, 0.8 * min(canvas.width, canvas.height))

    // One finger: inks, moves nothing.
    var before = r
    MultiTouch.drag(from: CGPoint(x: centre.x - 100 * k, y: centre.y + 100 * k), to: CGPoint(x: centre.x + 100 * k, y: centre.y - 100 * k))
    r = try readout(where: { $0.strokes == before.strokes + 1 && !$0.strokeActive }, "under anyInput a one-finger drag inks a stroke (had \(before.strokes))")
    XCTAssertEqual(r.centre.x, before.centre.x, accuracy: 1, "one finger did not pan (x): \(r.raw)")
    XCTAssertEqual(r.centre.y, before.centre.y, accuracy: 1, "one finger did not pan (y): \(r.raw)")
    XCTAssertEqual(r.zoom, before.zoom, accuracy: 0.001, "one finger did not zoom: \(r.raw)")
    log("anyInput one-finger ink", r)

    // Two fingers: pan, no ink.
    before = r
    MultiTouch.twoFingerDrag(from: centre, by: CGVector(dx: 0, dy: -160 * k))
    r = try readout(where: { $0.centre.y > before.centre.y + 60 * k / before.zoom }, "under anyInput a two-finger drag up pans (centre.y was \(before.centre.y))")
    XCTAssertEqual(r.strokes, before.strokes, "two fingers did not ink: \(r.raw)")
    log("anyInput two-finger drag", r)

    // Pinch out: zooms, no ink.
    before = r
    MultiTouch.pinch(at: centre, from: 0.48 * s, to: s)
    r = try readout(where: { $0.zoom > before.zoom * 1.3 }, "under anyInput a pinch out zooms in (was \(before.zoom))")
    XCTAssertEqual(r.strokes, before.strokes, "the pinch did not ink: \(r.raw)")
    log("anyInput pinch out", r)

    // Pinch in: zooms back out, no ink.
    before = r
    MultiTouch.pinch(at: centre, from: s, to: 0.4 * s)
    r = try readout(where: { $0.zoom < before.zoom * 0.7 }, "under anyInput a pinch in zooms out (was \(before.zoom))")
    XCTAssertEqual(r.strokes, before.strokes, "the pinch did not ink: \(r.raw)")
    log("anyInput pinch in", r)

    // One finger again, after the motion: still inks.
    before = r
    MultiTouch.drag(from: CGPoint(x: centre.x - 80 * k, y: centre.y - 80 * k), to: CGPoint(x: centre.x + 80 * k, y: centre.y + 80 * k))
    r = try readout(where: { $0.strokes == before.strokes + 1 && !$0.strokeActive }, "after panning and zooming a one-finger drag still inks (had \(before.strokes))")
    log("anyInput ink after motion", r)
    try inkLands(&r, "through the test-ink hook under anyInput")

    // The failure requirement is answered lazily to UIKit from the live page
    // set (no `require(toFail:)`): with fingers reaching PencilKit's drawing
    // recognizer and the document pan alike, UIKit asked and was told to wait.
    XCTAssertGreaterThan(r.failureRequirements, start.failureRequirements, "UIKit consulted the pan / pinch failure requirement on PencilKit's drawing recognizer during real touches: \(r.raw)")

    app.buttons["back to handwritten notes"].tap()
    XCTAssertTrue(app.buttons["+ new"].waitForExistence(timeout: 10))
  }

  // MARK: - Palm while the Pencil is down (#126)

  /// While an Apple Pencil is on the glass, a resting palm is just more
  /// fingers: it must not two-finger double-tap an undo, two-finger long-press
  /// a page delete, or tap a toolbar button in the web half. The simulator has
  /// no Pencil, so the "hold pencil" hook plays Pencil contact for 8 s; the
  /// same gestures are then repeated with the Pencil up to prove each one
  /// really does something when it is allowed to.
  private func runPalmWhilePencilDown() throws {
    launch(pencilSeen: true)
    try createNotebook(infinite: false)
    var r = try readout(where: { $0.pages == 1 && !$0.pencil && $0.tool == "pen" }, "a fresh notebook, pen in hand, no Pencil down")
    try inkLands(&r, "first stroke")
    try inkLands(&r, "second stroke")
    let strokes = r.strokes
    let centre = CGPoint(x: canvas.midX, y: canvas.midY)
    // The tool buttons carry `aria-pressed`, which WebKit exposes as a toggle, not a button.
    let eraser = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "eraser")).firstMatch
    XCTAssertTrue(eraser.waitForExistence(timeout: 5), app.debugDescription)

    app.buttons["test-hold-pencil-button"].tap()
    let held = Date()
    r = try readout(where: { $0.pencil }, "the hold hook puts the Pencil down")
    MultiTouch.twoFingerTaps(at: centre)
    MultiTouch.twoFingerHold(at: centre, seconds: 1.0)
    eraser.tap()
    XCTAssertLessThan(Date().timeIntervalSince(held), 7, "the palm gestures were played while the Pencil was down")
    r = try readout(where: { $0.pencil }, "the Pencil is still down")
    log("palm while pencil down", r)
    XCTAssertEqual(r.strokes, strokes, "a palm's two-finger double-tap does not undo while the Pencil is down: \(r.raw)")
    XCTAssertEqual(r.tool, "pen", "a palm tap on the toolbar does not switch tools while the Pencil is down: \(r.raw)")
    XCTAssertFalse(app.buttons["delete"].exists, "a palm's two-finger long-press does not ask to delete the page while the Pencil is down")

    r = try readout(where: { !$0.pencil }, "the Pencil lifts", timeout: 12)
    MultiTouch.twoFingerTaps(at: centre)
    r = try readout(where: { $0.strokes == strokes - 1 }, "with the Pencil up a two-finger double-tap undoes (had \(strokes))")
    eraser.tap()
    r = try readout(where: { $0.tool == "eraser" }, "with the Pencil up a toolbar tap switches to the eraser")
    MultiTouch.twoFingerHold(at: centre, seconds: 1.0)
    XCTAssertTrue(app.buttons["delete"].waitForExistence(timeout: 5), "with the Pencil up a two-finger long-press asks to delete the page")
    app.buttons["done"].tap()
    r = try readout(where: { $0.pages == 1 }, "the page is kept (the sheet was dismissed)")
    log("palm gestures with pencil up", r)

    app.buttons["back to handwritten notes"].tap()
    XCTAssertTrue(app.buttons["+ new"].waitForExistence(timeout: 10))
  }

  // MARK: - Helpers

  private func createNotebook(infinite: Bool) throws {
    // The web app: Handwritten tab → "+ new" → the create sheet → the notebook screen.
    let tab = app.buttons["handwritten"]
    XCTAssertTrue(tab.waitForExistence(timeout: 30), "the handwritten tab (the first-run screen clears once the pinned API fails)")
    tab.tap()
    let new = app.buttons["+ new"]
    XCTAssertTrue(new.waitForExistence(timeout: 10))
    new.tap()
    if infinite {
      let toggle = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "infinite note")).firstMatch
      XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
      toggle.tap()
    }
    let create = app.buttons[infinite ? "create infinite note" : "create notebook"]
    XCTAssertTrue(create.waitForExistence(timeout: 5), app.debugDescription)
    create.tap()
    // The native canvas (and the test strip over it) is up once the load gate opens.
    let ink = app.buttons["test-ink-button"]
    XCTAssertTrue(ink.waitForExistence(timeout: 20), app.debugDescription)
    let element = app.descendants(matching: .any).matching(identifier: "hnote-canvas").firstMatch
    if element.waitForExistence(timeout: 5), element.frame.height > 300 {
      canvas = element.frame
    } else {
      // From the strip: it spans the canvas's top edge; the canvas runs to the tab bar.
      let strip = ink.frame
      let bottom = app.buttons["handwritten"].exists ? app.buttons["handwritten"].frame.minY : app.windows.firstMatch.frame.maxY
      canvas = CGRect(x: strip.minX - 8, y: strip.minY, width: app.windows.firstMatch.frame.width - (strip.minX - 8) * 2, height: bottom - strip.minY)
    }
    XCTAssertGreaterThan(canvas.width, 300, "canvas frame \(canvas)")
    XCTAssertGreaterThan(canvas.height, 300, "canvas frame \(canvas)")
    // Keep gestures clear of the edges and of the test strip along the top.
    canvas = canvas.insetBy(dx: 24, dy: 40)
    k = min(1, min(canvas.width, canvas.height) / 700)
    _ = try readout(where: { $0.pages >= 1 }, "the page is laid out")
  }

  /// The first readout that matches `predicate` and has stopped changing
  /// (identical to the sample 0.4 s before it: deceleration, the zoom bake,
  /// the #95 centring and the window placement are over) within `timeout`,
  /// or a failure naming `what` and the last readout seen. Settled, so that a
  /// step never reads a transient — pull-to-add briefly reports the new page
  /// as active before the centring on a short viewport puts the old one back
  /// (the iPhone flake in the review of #99) — and so that the next gesture
  /// never starts while the app is still busy with this one.
  private func readout(where predicate: (Readout) -> Bool, _ what: String, timeout: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line) throws -> Readout {
    let label = app.descendants(matching: .any).matching(identifier: "gesture-readout").firstMatch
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
    throw NSError(domain: "GestureMatrix", code: 1, userInfo: [NSLocalizedDescriptionKey: what])
  }

  /// A readout that has stopped changing, whatever it says.
  private func settledReadout(_ what: String, timeout: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line) throws -> Readout {
    try readout(where: { _ in true }, "a settled readout \(what)", timeout: timeout, file: file, line: line)
  }

  /// The test-ink hook puts one more stroke on the active page.
  private func inkLands(_ r: inout Readout, _ when: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let had = r.strokes
    app.buttons["test-ink-button"].tap()
    r = try readout(where: { $0.strokes == had + 1 }, "a stroke lands \(when) (had \(had))", file: file, line: line)
  }

  private func log(_ name: String, _ r: Readout) {
    step += 1
    NSLog("GESTURE_MATRIX %02d %@: %@", step, name, r.raw)
  }
}
