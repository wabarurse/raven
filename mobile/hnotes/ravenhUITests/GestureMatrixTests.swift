import XCTest

/// The gesture regression matrix (user, after #97/#98: "ok now i cant zoom +
/// pan"): real touches on the simulator against a paged notebook and an
/// infinite note, with the canvas pencil-only (the iPad + Pencil case, forced
/// through the persisted `hnote.pencilSeen` flag). The simulator has no Pencil,
/// so "ink still lands" uses the test-ink hook (a stroke appended through the
/// same path as a drawn one) and "while a stroke is in progress" plays
/// PencilKit's `canvasViewDidBeginUsingTool` for four seconds (the hold hook).
/// Everything is read back through the `gesture-readout` label
/// (`TwozeroHnoteGroundView.gestureReadout`) because XCUITest cannot see
/// inside PencilKit. Fingers are synthesized by `MultiTouch`.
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
    /// The active page's top edge relative to the canvas viewport's top.
    var pageTop = 0.0
    var viewport = CGSize.zero
    /// `PageFit.minimumPageWidthFraction` (`fit=`): the resting page's share of the viewport's width.
    var fit = 1.0
    /// At the paged fit: the page is `fit` × the viewport wide.
    var pageAtFitWidth: Bool { abs(pageWidth - fit * viewport.width) < 1.5 }
    var policy = ""
    var drawing = ""
    var strokeActive = false
    /// How often UIKit asked the scroll view whether its pan / pinch must wait
    /// for PencilKit's drawing recognizer and was told yes (`rqf=`).
    var failureRequirements = 0
    /// The worst |offset − where the finger put it| during the last drag,
    /// counted only while inside the content's real range (`follow=`), and the
    /// frames there where the finger moved but the content did not (`stalls=`).
    var follow = 0.0
    var stalls = 0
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
        case "pageTop": pageTop = Double(value) ?? pageTop
        case "viewport": if let p = pair("x") { viewport = CGSize(width: p.0, height: p.1) }
        case "fit": fit = Double(value) ?? fit
        case "policy": policy = value
        case "drawing": drawing = value
        case "stroke": strokeActive = value == "true"
        case "rqf": failureRequirements = Int(value) ?? failureRequirements
        case "follow": follow = Double(value) ?? follow
        case "stalls": stalls = Int(value) ?? stalls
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
    // The matrix's coordinates are portrait; a rotation test must not leak into the next test.
    XCUIDevice.shared.orientation = .portrait
  }

  func testPagedNotebookGestureMatrix() throws { try runMatrix(infinite: false) }
  func testInfiniteNoteGestureMatrix() throws { try runMatrix(infinite: true) }
  func testAnyInputFingerInksTwoFingersPanPinchZooms() throws { try runAnyInputMatrix() }
  func testPanFollowsTheFingerAcrossPagesAndAfterZoom() throws { try runFreePanMatrix() }

  /// `-hnote.pencilSeen 1`: an Apple Pencil has been seen → `.pencilOnly`, one
  /// finger pans; `0`: never seen (an iPhone, a Pencil-less iPad) → `.anyInput`,
  /// one finger inks and two pan. (The launch-argument domain outranks what an
  /// earlier run may have persisted.)
  private func launch(pencilSeen: Bool) {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_RESET", "1", "-hnote.pencilSeen", pencilSeen ? "1" : "0", "-RAVENH_GESTURE_LOG", "1"]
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

    // Pinch in past fit: zooms out. Paged (round 3/4), the floor is the fit: a
    // pinch past it rubber-bands back to the centred page at the fit width.
    before = r
    MultiTouch.pinch(at: centre, from: s, to: 0.33 * s)
    if infinite {
      r = try readout(where: { $0.zoom < before.zoom * 0.6 }, "pinch in zooms out (was \(before.zoom))")
    } else {
      // XCTest's synthesized pinch delivers ≈0.37× of scale for a 0.33× finger
      // ratio (UIKit's pinch begins after its slop), so from the ≈2–2.3× the
      // previous steps leave the page at (Xcode 27.2), ONE pinch ends at
      // 0.74–0.87× — still above the 0.65× fit, where the page legitimately
      // rests (no rubber band above the floor). The precondition, not the app,
      // was wrong: pinch in until a pinch crosses the fit, then the page must
      // rubber-band back to it, centred at the fit width.
      r = try readout(where: { $0.zoom < before.zoom * 0.95 }, "pinch in zooms out (was \(before.zoom))")
      var extra = 0
      while !(r.pageAtFitWidth && abs(r.pageDx) < 2), r.pageWidth > r.fit * r.viewport.width + 1.5, extra < 3 {
        extra += 1
        MultiTouch.pinch(at: centre, from: s, to: 0.33 * s)
        let prior = r
        r = try readout(where: { $0.zoom < prior.zoom * 0.95 || $0.pageAtFitWidth }, "pinch in \(extra + 1) zooms out further (was \(prior.zoom))")
      }
      r = try readout(where: { $0.pageAtFitWidth && abs($0.pageDx) < 2 }, "pinch in past the fit rubber-bands back, the page centred at the fit width (was \(before.zoom), \(extra + 1) pinches)")
    }
    log("pinch in", r)
    try inkLands(&r, "after pinching in")

    // A drag after the pinch: the paged document (at the fit, narrower than
    // the viewport) stays centred across, the infinite canvas keeps the new position.
    before = r
    // Paged, now really at the fit (see the pinch above): a page shorter than
    // the viewport, so a long upward drag would be a pull past the last page
    // and add one — keep this drag short of the pull-to-add threshold.
    MultiTouch.drag(from: CGPoint(x: centre.x, y: centre.y + 100 * k), to: CGPoint(x: centre.x, y: centre.y + (infinite ? -60 : 40) * k), settle: 1.5)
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
      r = try readout(where: { $0.pages == before.pages + 1 }, "pull-to-add adds a page (had \(before.pages))")
      log("pull to add", r)
      try inkLands(&r, "after pull-to-add (on the active page)")
    } else {
      XCTAssertEqual(r.pages, 1, "an infinite note stays one canvas")
    }

    // Undo is enabled only when strokes really reached PencilKit.
    XCTAssertTrue(app.buttons["undo"].isEnabled)
    app.buttons["back-button"].tap()
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "notebook-row").firstMatch.waitForExistence(timeout: 10))
  }

  // MARK: - The resting fit (canvas feedback rounds 3 and 4)

  /// "The top of the page aligning with the bottom of the bar" (round 3) and
  /// "smaller min page size (smaller width) … the side edges don't need to"
  /// (round 4): at the minimum zoom a paged notebook's page is
  /// `PageFit.minimumPageWidthFraction` of the canvas's width, centred with
  /// equal side margins, and its top edge is the tool bar's bottom edge —
  /// on open, after a pinch past the fit (a rubber band back), in landscape
  /// after a rotation and back in portrait. Screenshots go to
  /// `RAVENH_SHOTS_DIR` when set (`TEST_RUNNER_RAVENH_SHOTS_DIR`).
  func testRestingFitIsCentredUnderTheBar() throws {
    launch(pencilSeen: true)
    defer { XCUIDevice.shared.orientation = .portrait }
    try createNotebook(infinite: false)
    for (name, orientation) in [("portrait", UIDeviceOrientation.portrait), ("landscape", .landscapeLeft), ("portrait-again", .portrait)] {
      XCUIDevice.shared.orientation = orientation
      Thread.sleep(forTimeInterval: 1)
      let rest = try assertRestingFit("\(name), at rest", shot: "fit-\(name)")
      XCTAssertEqual(rest.viewport.width > rest.viewport.height, orientation.isLandscape, "the device really is in \(name): \(rest.raw)")
      // The pinch past the fit, in portrait: the synthesized touches are in
      // portrait coordinates (landscape gets the rotation refit only).
      guard orientation == .portrait else { continue }
      let element = app.descendants(matching: .any).matching(identifier: "hnote-canvas").firstMatch
      let area = element.frame.insetBy(dx: 24, dy: 40)
      let s = min(420, 0.8 * min(area.width, area.height))
      MultiTouch.pinch(at: CGPoint(x: area.midX, y: area.midY), from: s, to: 0.33 * s)
      // Back to the fit's zoom, anchored where the pinch was: the page is
      // taller than the viewport, so it may stay scrolled down — check the
      // zoom and width, then scroll back to the top to reassert the alignment.
      let r = try readout(where: { $0.pageAtFitWidth && abs($0.pageDx) < 1 && $0.pageTop <= 0.5 }, "a pinch past the fit rubber-bands back to it (\(name))")
      log("resting fit \(name), after a pinch past the fit", r)
      if r.pageTop < -1 {
        MultiTouch.drag(from: CGPoint(x: area.midX, y: area.minY + 40), to: CGPoint(x: area.midX, y: area.maxY - 40), duration: 0.6, settle: 1.2)
      }
      try assertRestingFit("\(name), after a pinch past the fit and back to the top", shot: nil)
    }
  }

  @discardableResult
  private func assertRestingFit(_ when: String, shot: String?, file: StaticString = #filePath, line: UInt = #line) throws -> Readout {
    let r = try readout(where: { abs($0.pageTop) < 1 && $0.pageAtFitWidth && abs($0.pageDx) < 1 }, "the page is centred at the fit width, top at the viewport's top (\(when))", file: file, line: line)
    let bar = app.descendants(matching: .any).matching(identifier: "tool-bar").firstMatch
    let element = app.descendants(matching: .any).matching(identifier: "hnote-canvas").firstMatch
    XCTAssertTrue(bar.exists && element.exists, "the tool bar and the canvas are on screen (\(when))", file: file, line: line)
    XCTAssertEqual(element.frame.minY + r.pageTop, bar.frame.maxY, accuracy: 1, "the page's top is the bar's bottom (\(when)): bar \(bar.frame), canvas \(element.frame), \(r.raw)", file: file, line: line)
    XCTAssertEqual(r.viewport.width, element.frame.width, accuracy: 1, "the readout's viewport is the canvas (\(when))", file: file, line: line)
    // Narrower than the canvas (side margins), centred: equal margins left and right.
    XCTAssertEqual(r.fit, 0.65, accuracy: 0.001, "the minimum page is 0.65 of the canvas (fit \(r.fit), \(when))", file: file, line: line)
    XCTAssertGreaterThan(r.fit, 0.6, "…but not tiny (fit \(r.fit), \(when))", file: file, line: line)
    XCTAssertEqual(r.pageWidth, element.frame.width * r.fit, accuracy: 1.5, "the page is \(r.fit) of the canvas's width (\(when))", file: file, line: line)
    let leftMargin = element.frame.width / 2 + r.pageDx - r.pageWidth / 2
    let rightMargin = element.frame.width - (element.frame.width / 2 + r.pageDx + r.pageWidth / 2)
    XCTAssertGreaterThan(leftMargin, 20, "side margins at the fit (\(when)): \(r.raw)", file: file, line: line)
    XCTAssertEqual(leftMargin, rightMargin, accuracy: 1.5, "the page is centred across (\(when)): \(r.raw)", file: file, line: line)
    log("resting fit \(when)", r)
    if let shot {
      let screenshot = XCUIScreen.main.screenshot()
      let attachment = XCTAttachment(screenshot: screenshot)
      attachment.name = shot
      attachment.lifetime = .keepAlways
      add(attachment)
      if let dir = ProcessInfo.processInfo.environment["RAVENH_SHOTS_DIR"], !dir.isEmpty {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("\(shot).png")))
      }
    }
    return r
  }

  // MARK: - No barriers (canvas feedback round 2)

  /// User, on their iPad: "zoom + pan behavior doesn't work, feels like there
  /// are barriers on the page." GoodNotes' model: inside the content the page
  /// is glued to the finger — every frame of a drag puts the content exactly
  /// where the finger says (`follow` ≈ 0, no `stalls`), across page gaps, at
  /// any zoom, straight after a pinch and in the drag half of a pinch-then-drag;
  /// only past the real edges does it rubber-band. Paged, pencil-only (one
  /// finger pans), three pages.
  private func runFreePanMatrix() throws {
    launch(pencilSeen: true)
    try createNotebook(infinite: false)
    var r = try readout(where: { $0.policy == "pencilOnly" && $0.pages == 1 }, "a pencil-only paged notebook")
    for n in 2...3 {
      app.buttons["add page"].tap()
      XCTAssertTrue(app.buttons["grid dark"].waitForExistence(timeout: 5))
      app.buttons["grid dark"].tap()
      r = try readout(where: { $0.pages == n }, "add page makes \(n) pages")
    }
    let centre = CGPoint(x: canvas.midX, y: canvas.midY)
    let s = min(420, 0.8 * min(canvas.width, canvas.height))
    let span = canvas.height - 40

    // "add page" lands on the new (last) page. Walk back up the notebook in
    // long, slow, continuous drags (finger down): each crosses a page gap, the
    // active page goes back to the first and the finger never loses the page.
    // (Up the notebook, not down: past the last page a pull adds a page.)
    _ = try settledReadout("settled after adding pages")
    var before = r
    for i in 0..<8 {
      before = r
      MultiTouch.drag(from: CGPoint(x: centre.x, y: canvas.minY + 20), to: CGPoint(x: centre.x, y: canvas.minY + 20 + span), duration: 1.2, settle: 0.6)
      r = try settledReadout("after drag \(i)")
      try assertFollowed(r, "drag \(i) up the notebook (active \(before.active) → \(r.active))")
      if i == 0 { log("long drag across a page gap", r) }
      if r.active == 0 && abs(r.offset.y - before.offset.y) < 1 { break }
    }
    XCTAssertEqual(r.active, 0, "dragging up the notebook reaches its first page: \(r.raw)")
    XCTAssertEqual(r.pages, 3, "no page was added on the way: \(r.raw)")
    log("walked to the first page", r)

    // A finger that rests a moment before it moves (a careful pan, a hand put
    // down first) still pans: no held-touch recognizer on the page takes it.
    before = r
    MultiTouch.restThenDrag(from: CGPoint(x: centre.x, y: centre.y + 150 * k), to: CGPoint(x: centre.x, y: centre.y - 150 * k))
    r = try settledReadout("rest then drag")
    log("rest then drag", r)
    XCTAssertGreaterThan(r.centre.y, before.centre.y + 100 * k / before.zoom, "a drag that starts after resting the finger still pans: \(r.raw)")
    try assertFollowed(r, "a rest-then-drag")
    before = r
    MultiTouch.restThenPinch(at: centre, from: 0.48 * s, to: s)
    r = try settledReadout("rest then pinch")
    log("rest then pinch", r)
    XCTAssertGreaterThan(r.zoom, before.zoom * 1.3, "a pinch that starts after resting both fingers still zooms: \(r.raw)")
    before = r
    MultiTouch.restThenTwoFingerDrag(from: centre, by: CGVector(dx: 0, dy: 160 * k))
    r = try settledReadout("rest then two-finger drag")
    log("rest then two-finger drag", r)
    XCTAssertLessThan(r.centre.y, before.centre.y - 60 * k / before.zoom, "a two-finger drag after resting both fingers still pans: \(r.raw)")
    XCTAssertEqual(r.pages, 3, "resting two fingers did not delete a page: \(r.raw)")
    // Back to the opening zoom for the rest.
    before = r
    MultiTouch.pinch(at: centre, from: s, to: 0.48 * s)
    r = try readout(where: { $0.zoom < before.zoom * 0.8 }, "pinch back out (was \(before.zoom))")

    // Pinch out, then pan both ways — inside the zoomed content nothing resists.
    before = r
    MultiTouch.pinch(at: centre, from: 0.48 * s, to: s)
    r = try readout(where: { $0.zoom > before.zoom * 1.3 }, "pinch out zooms in (was \(before.zoom))")
    log("pinch out", r)
    before = r
    MultiTouch.drag(from: CGPoint(x: centre.x, y: centre.y - 160 * k), to: CGPoint(x: centre.x, y: centre.y + 160 * k), duration: 0.8, settle: 1.0)
    r = try settledReadout("zoomed drag down")
    try assertFollowed(r, "a drag down right after the pinch")
    XCTAssertLessThan(r.centre.y, before.centre.y - 80 * k / before.zoom, "the zoomed drag down moved the content: \(r.raw)")
    before = r
    MultiTouch.drag(from: CGPoint(x: centre.x + 140 * k, y: centre.y), to: CGPoint(x: centre.x - 140 * k, y: centre.y), duration: 0.8, settle: 1.0)
    r = try settledReadout("zoomed drag left")
    try assertFollowed(r, "a sideways drag on the zoomed page")
    log("zoomed drags", r)

    // Pinch then pan without lifting: the pan half follows the fingers.
    before = r
    MultiTouch.pinchThenDrag(at: centre, from: 0.95 * s, to: 0.6 * s, drag: CGVector(dx: 0, dy: -180 * k))
    r = try readout(where: { $0.zoom < before.zoom * 0.95 }, "the pinch half zooms out (was \(before.zoom))")
    try assertFollowed(r, "the pan half of a pinch-then-pan")
    log("pinch then pan", r)

    // Zoom out until the page fits the width, then pan straight away: the
    // notebook still scrolls vertically through its pages (fitting horizontally
    // must not make the document inert).
    before = r
    MultiTouch.pinch(at: centre, from: s, to: 0.33 * s)
    // (Round 3: the floor is the fit, so the pinch ends there, not further out.)
    r = try readout(where: { $0.zoom < before.zoom * 0.95 && $0.pageAtFitWidth }, "pinch in zooms out to the fit (was \(before.zoom))")
    log("pinch in", r)
    if r.content.height > r.viewport.height + 100 {
      before = r
      MultiTouch.drag(from: CGPoint(x: centre.x, y: centre.y + 150 * k), to: CGPoint(x: centre.x, y: centre.y - 150 * k), duration: 0.8, settle: 1.2)
      r = try settledReadout("drag after pinching in")
      try assertFollowed(r, "a drag straight after pinching in")
      XCTAssertGreaterThan(r.centre.y, before.centre.y + 60 * k / before.zoom, "after pinching in, a drag still scrolls the notebook: \(r.raw)")
      log("drag after pinch in", r)
    }
    try inkLands(&r, "after the free-pan matrix")
  }

  private func assertFollowed(_ r: Readout, _ what: String, file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertLessThanOrEqual(r.follow, 2, "\(what): the content left the finger by \(r.follow) pt inside the content (a barrier): \(r.raw)", file: file, line: line)
    XCTAssertEqual(r.stalls, 0, "\(what): the content stalled under a moving finger \(r.stalls) times (a barrier): \(r.raw)", file: file, line: line)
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

    // Strokes really reached PencilKit.
    XCTAssertTrue(app.buttons["undo"].isEnabled)
    app.buttons["back-button"].tap()
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "notebook-row").firstMatch.waitForExistence(timeout: 10))
  }

  // MARK: - Helpers

  private func createNotebook(infinite: Bool) throws {
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 15))
    app.buttons["new-notebook-button"].tap()
    XCTAssertTrue(app.staticTexts["new handwritten note"].waitForExistence(timeout: 5))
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
    XCTAssertTrue(element.waitForExistence(timeout: 10), "the canvas element")
    canvas = element.frame
    XCTAssertGreaterThan(canvas.width, 300, "canvas frame \(canvas)")
    XCTAssertGreaterThan(canvas.height, 300, "canvas frame \(canvas)")
    // Keep gestures clear of the edges (and the toolbar above the canvas).
    canvas = canvas.insetBy(dx: 24, dy: 40)
    k = min(1, min(canvas.width, canvas.height) / 700)
    // The load gate: the readout exists once the page is on screen.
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
