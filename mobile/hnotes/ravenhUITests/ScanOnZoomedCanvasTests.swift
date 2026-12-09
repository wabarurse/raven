import XCTest

/// Where scanned pages (`ScanTests`) meet the page canvas owning the zoom
/// (`EraserMatrixTests.assertRecordedPenWidthIsPageFixed`): a scan imported into
/// an INFINITE notebook lands in the middle of the screen even after the canvas
/// has been panned (its origin on screen) and zoomed, and ink drawn over it lands
/// under the finger with the same recorded page width as ink elsewhere; scans
/// imported as PAGES into a paged notebook give pages whose canvases zoom and
/// record like any other page. `.anyInput` (`-hnote.pencilSeen 0`): a finger
/// inks, two fingers pan / pinch. Read through `gesture-readout`.
final class ScanOnZoomedCanvasTests: XCTestCase {
  private struct Readout {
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
    func pair(_ key: String) -> CGPoint {
      let parts = (values[key] ?? "").split(separator: ",").compactMap { Double($0) }
      return parts.count == 2 ? CGPoint(x: parts[0], y: parts[1]) : CGPoint(x: CGFloat.nan, y: .nan)
    }
    var strokes: Int { int("strokes") }
    var strokeActive: Bool { values["stroke"] == "true" }
  }

  private var app: XCUIApplication!

  override func setUp() {
    continueAfterFailure = false
    XCTAssertTrue(MultiTouch.available, "multi-touch synthesis is unavailable")
    XCUIDevice.shared.orientation = .portrait
  }

  private var canvasFrame: CGRect { app.descendants(matching: .any).matching(identifier: "hnote-canvas").firstMatch.frame }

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
    throw NSError(domain: "ScanOnZoomedCanvas", code: 1, userInfo: [NSLocalizedDescriptionKey: what])
  }

  private func log(_ name: String, _ r: Readout) { NSLog("SCAN_ZOOM %@: %@", name, r.raw) }

  private func waitFor(_ format: String, _ args: [Any], _ object: Any, timeout: TimeInterval = 8) {
    expectation(for: NSPredicate(format: format, argumentArray: args), evaluatedWith: object)
    waitForExpectations(timeout: timeout)
  }

  /// Launches with the generated scanner, scans two pages into the pool, then
  /// creates a notebook.
  private func launchWithScans(infinite: Bool) throws {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_RESET", "1",
                           "-RAVENH_FAKE_SCANS", "1", "-hnote.pencilSeen", "0"]
    app.launch()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 15))
    app.buttons["scans-section-button"].tap()
    app.buttons["scan-button"].tap()
    waitFor("count == %d", [2], app.buttons.matching(identifier: "scan-thumb"))
    app.buttons["files"].tap()
    app.buttons["new-notebook-button"].tap()
    if infinite {
      let toggle = app.descendants(matching: .any).matching(identifier: "infinite-toggle").firstMatch
      XCTAssertTrue(toggle.waitForExistence(timeout: 5))
      toggle.tap()
      waitFor("value == %@", ["on"], toggle, timeout: 2)
    }
    let create = app.buttons["create-button"]
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    create.tap()
    XCTAssertTrue(app.buttons["test-ink-button"].waitForExistence(timeout: 15))
    _ = try readout(where: { $0.values["policy"] == "anyInput" && $0.double("pageWidth") > 100 }, "the notebook takes finger ink")
  }

  /// Picks the first `count` scans in "+ scan" and imports them.
  private func importScans(_ count: Int) {
    app.buttons["import-scan-button"].revealInToolbarAndTap(app)
    let picks = app.buttons.matching(identifier: "scan-pick")
    XCTAssertTrue(picks.firstMatch.waitForExistence(timeout: 3))
    for index in 0..<count { picks.element(boundBy: index).tap() }
    app.buttons["import-scans-button"].tap()
    waitFor("exists == false", [], app.descendants(matching: .any)["sheet"])
  }

  /// The page under the readout's active page, in screen points (inset 8).
  private func pageRect(_ r: Readout) -> CGRect {
    let frame = canvasFrame
    let viewportWidth = Double(r.values["viewport"]?.split(separator: "x").first ?? "") ?? Double(frame.width)
    let pageWidth = r.double("pageWidth")
    return CGRect(x: frame.minX + (viewportWidth - pageWidth) / 2 + r.double("pageDx"), y: frame.minY + r.double("pageTop"),
                  width: pageWidth, height: pageWidth * 11 / 8.5).intersection(frame).insetBy(dx: 8, dy: 8)
  }

  func testAScanLandsMidScreenOnAPannedZoomedInfiniteCanvasAndInkOverItIsTrue() throws {
    try launchWithScans(infinite: true)
    var frame = canvasFrame
    var mid = CGPoint(x: frame.midX, y: frame.midY)
    // A reference line far from where the scan will go.
    MultiTouch.drag(from: CGPoint(x: mid.x - 60, y: frame.minY + 120), to: CGPoint(x: mid.x + 60, y: frame.minY + 120), duration: 0.35, settle: 0.6)
    let reference = try readout(where: { $0.strokes == 1 && $0.double("inkPage") > 0 && !$0.strokeActive }, "a reference line")

    // Pan the canvas origin to the middle of the screen (no fling: hold before lifting).
    let c = reference.pair("centre"), zoom0 = reference.double("zoom")
    func panFinger(_ dx: CGFloat) -> MultiTouch.Finger {
      let start = CGPoint(x: mid.x + dx, y: mid.y)
      var finger = MultiTouch.Finger(start: start, lift: 0)
      finger.move(to: CGPoint(x: start.x + c.x * zoom0, y: start.y + c.y * zoom0), over: 0.8)
      finger.hold(until: 1.2)
      return finger
    }
    MultiTouch.perform([panFinger(-30), panFinger(30)], settle: 1.0)
    let panned = try readout(where: { !$0.strokeActive }, "panned to the canvas origin")
    let p = panned.pair("centre")
    XCTAssertTrue(abs(p.x) < 120 && abs(p.y) < 200, "the canvas origin is on screen: \(panned.raw)")
    // Zoom in (not 1).
    MultiTouch.pinch(at: mid, from: 80, to: 200)
    let zoomed = try readout(where: { $0.double("zoom") > panned.double("zoom") * 1.4 && !$0.strokeActive }, "zoomed in", timeout: 10)
    log("before import", zoomed)

    importScans(1)
    let placed = try readout(where: { $0.int("images") == 1 }, "the scan is on the canvas")
    log("scan placed", placed)
    frame = canvasFrame
    mid = CGPoint(x: frame.width / 2, y: frame.height / 2)  // readout coordinates are the canvas view's own
    let imageMid = placed.pair("imagesMid")
    XCTAssertEqual(imageMid.x, mid.x, accuracy: 4, "the scan is centred on screen horizontally: \(placed.raw)")
    XCTAssertEqual(imageMid.y, mid.y, accuracy: 4, "the scan is centred on screen vertically: \(placed.raw)")
    XCTAssertEqual(placed.values["offset"], zoomed.values["offset"], "placing the scan did not move the canvas: \(placed.raw)")
    XCTAssertEqual(placed.double("zoom"), zoomed.double("zoom"), accuracy: 0.001, "placing the scan did not zoom")

    // Ink over the scan: under the finger, in base coordinates, same page width.
    let screenMid = CGPoint(x: frame.midX, y: frame.midY)
    let z = placed.double("zoom"), centre = placed.pair("centre")
    MultiTouch.drag(from: CGPoint(x: screenMid.x - 50, y: screenMid.y + 30), to: CGPoint(x: screenMid.x + 50, y: screenMid.y + 30), duration: 0.35, settle: 0.6)
    let over = try readout(where: { $0.strokes == 2 && !$0.strokeActive }, "a line over the scan is ink")
    log("ink over scan", over)
    let at = over.pair("inkAt")
    let expected = CGPoint(x: centre.x - 50 / z, y: centre.y + 30 / z)
    XCTAssertEqual(at.x, expected.x, accuracy: 15, "the line starts under the finger (x): \(over.raw)")
    XCTAssertEqual(at.y, expected.y, accuracy: 15, "the line starts under the finger (y): \(over.raw)")
    XCTAssertEqual(over.double("inkPage"), reference.double("inkPage"), accuracy: 0.06 * reference.double("inkPage"),
                   "ink over the scan has the page width of ink elsewhere: reference \(reference.raw) over \(over.raw)")
    XCTAssertEqual(over.double("canvasZoom"), z, accuracy: 0.01 * z, "the canvas owns the zoom: \(over.raw)")
    XCTAssertEqual(over.int("images"), 1, "drawing over the scan did not move or drop it")
    XCTAssertEqual(over.values["imagesMid"], placed.values["imagesMid"], "drawing over the scan did not move it")
    XCTAssertEqual(over.double("reloads"), placed.double("reloads"), "drawing did not re-set the drawing")
  }

  /// The images' bounding-box middle in canvas (base) coordinates: the canvas
  /// point under the screen centre plus the box's offset from it at the zoom.
  /// Independent of the anchor, so it must not change across a re-anchor.
  private func imagesCanvasMid(_ r: Readout) -> CGPoint {
    let frame = canvasFrame, mid = r.pair("imagesMid"), centre = r.pair("centre"), z = r.double("zoom")
    return CGPoint(x: centre.x + (mid.x - frame.width / 2) / z, y: centre.y + (mid.y - frame.height / 2) / z)
  }

  /// Pans the infinite canvas `taps` × (900, 1400) screen points through the
  /// UI-test hook (no fling, no finger), back to back.
  private func panAway(taps: Int) {
    let button = app.buttons["test-pan-button"]
    for _ in 0..<taps { button.revealInToolbarAndTap(app) }
  }

  /// Round 3's re-anchor (a drawing re-set at rest, under the ground view's
  /// cover) meets scan placement: an image placed before ~14 000 points of
  /// travel keeps its canvas position across the re-anchor; a scan placed right
  /// after the travel (re-anchor pending or its cover up) lands mid-screen, the
  /// cover lifts, ink over it lands under the finger at the page width, and both
  /// images stay put through a second re-anchor.
  func testScansPlacedAroundAReanchorStayWhereTheyWerePut() throws {
    try launchWithScans(infinite: true)
    let frame = canvasFrame
    let screenMid = CGPoint(x: frame.midX, y: frame.midY)
    MultiTouch.drag(from: CGPoint(x: screenMid.x - 60, y: frame.minY + 120), to: CGPoint(x: screenMid.x + 60, y: frame.minY + 120), duration: 0.35, settle: 0.6)
    let reference = try readout(where: { $0.strokes == 1 && $0.double("inkPage") > 0 && !$0.strokeActive }, "a reference line")

    importScans(1)
    let first = try readout(where: { $0.int("images") == 1 }, "the first scan is placed")
    let firstAt = imagesCanvasMid(first)
    log("first scan", first)

    panAway(taps: 10)  // (9000, 14000): past anchorMax on y
    importScans(1)
    let second = try readout(where: { $0.int("images") == 2 && $0.int("reanchors") > first.int("reanchors") && $0.double("zoomCover") == 0 },
                             "the second scan is placed, the re-anchor happened and its cover lifted", timeout: 10)
    log("second scan after a re-anchor", second)
    XCTAssertGreaterThan(second.int("reanchorCovers"), first.int("reanchorCovers"), "the re-anchor was covered: \(second.raw)")
    let c = second.pair("centre")
    XCTAssertTrue(abs(c.y - first.pair("centre").y) > 13_000, "the canvas travelled ~14 000 points: \(second.raw)")
    // The box spans both images; the first is ~14 000 points away, so the box's middle is
    // half-way. The first image's place is checked through the box: box mid = (first + second) / 2.
    let boxAt = imagesCanvasMid(second)
    let secondAt = CGPoint(x: 2 * boxAt.x - firstAt.x, y: 2 * boxAt.y - firstAt.y)
    XCTAssertEqual(secondAt.x, c.x, accuracy: 3, "the second scan is centred on screen (x): \(second.raw)")
    XCTAssertEqual(secondAt.y, c.y, accuracy: 3, "the second scan is centred on screen (y): \(second.raw)")

    // Ink over the second scan: under the finger, same page width.
    MultiTouch.drag(from: CGPoint(x: screenMid.x - 50, y: screenMid.y + 30), to: CGPoint(x: screenMid.x + 50, y: screenMid.y + 30), duration: 0.35, settle: 0.6)
    let over = try readout(where: { $0.strokes == 2 && !$0.strokeActive }, "a line over the second scan")
    log("ink over the second scan", over)
    let z = over.double("zoom"), at = over.pair("inkAt"), oc = over.pair("centre")
    XCTAssertEqual(at.x, oc.x - 50 / z, accuracy: 15, "the line starts under the finger (x): \(over.raw)")
    XCTAssertEqual(at.y, oc.y + 30 / z, accuracy: 15, "the line starts under the finger (y): \(over.raw)")
    XCTAssertEqual(over.double("inkPage"), reference.double("inkPage"), accuracy: 0.06 * reference.double("inkPage"),
                   "ink after the re-anchor has the page width of ink before it: \(reference.raw) / \(over.raw)")

    // A second re-anchor: both images keep their canvas positions.
    panAway(taps: 10)
    let again = try readout(where: { $0.int("reanchors") > over.int("reanchors") && $0.double("zoomCover") == 0 && !$0.strokeActive },
                            "a second re-anchor, cover lifted", timeout: 10)
    log("after a second re-anchor", again)
    let boxAgain = imagesCanvasMid(again)
    XCTAssertEqual(boxAgain.x, boxAt.x, accuracy: 3, "the images stay put across a re-anchor (x): \(second.raw) / \(again.raw)")
    XCTAssertEqual(boxAgain.y, boxAt.y, accuracy: 3, "the images stay put across a re-anchor (y): \(second.raw) / \(again.raw)")
    XCTAssertEqual(again.int("images"), 2)
    XCTAssertEqual(again.strokes, 2, "no ink lost across the re-anchors")
  }

  func testScansImportedAsPagesZoomAndRecordLikeOtherPages() throws {
    try launchWithScans(infinite: false)
    let fit = try readout(where: { $0.double("zoom") > 0 }, "the fit")
    var rect = pageRect(fit)
    MultiTouch.drag(from: CGPoint(x: rect.midX - 60, y: rect.midY), to: CGPoint(x: rect.midX + 60, y: rect.midY), duration: 0.35, settle: 0.6)
    let reference = try readout(where: { $0.strokes == 1 && $0.double("inkPage") > 0 && !$0.strokeActive }, "a line on page 1")
    log("page 1 line", reference)

    importScans(2)
    waitFor("value == %@", ["page 2 of 3"], app.buttons["pages-button"])
    let scanned = try readout(where: { $0.int("active") == 1 && $0.strokes == 0 && !$0.strokeActive }, "the first scanned page is in front")
    rect = pageRect(scanned)
    MultiTouch.drag(from: CGPoint(x: rect.midX - 60, y: rect.midY), to: CGPoint(x: rect.midX + 60, y: rect.midY), duration: 0.35, settle: 0.6)
    let atFit = try readout(where: { $0.int("active") == 1 && $0.strokes == 1 && !$0.strokeActive }, "a line on the scanned page")
    log("scanned page line at the fit", atFit)
    XCTAssertEqual(atFit.double("inkPage"), reference.double("inkPage"), accuracy: 0.06 * reference.double("inkPage"),
                   "the scanned page records the page width of page 1: \(reference.raw) / \(atFit.raw)")
    XCTAssertEqual(atFit.double("canvasZoom"), atFit.double("zoom"), accuracy: 0.01 * atFit.double("zoom"), "the canvas owns the zoom: \(atFit.raw)")

    // Pinch in the middle of the scanned PAGE (the middle of the screen can be the
    // gap between two pages: one finger on a page alone inks under `.anyInput`).
    MultiTouch.pinch(at: CGPoint(x: rect.midX, y: rect.midY), from: 80, to: 240)
    let zoomed = try readout(where: { $0.double("zoom") > atFit.double("zoom") * 1.5 && !$0.strokeActive }, "zoomed in on the scanned page", timeout: 10)
    XCTAssertEqual(zoomed.double("canvasZoom"), zoomed.double("zoom"), accuracy: 0.01 * zoomed.double("zoom"), "the scanned page's canvas owns the zoom: \(zoomed.raw)")
    XCTAssertEqual(zoomed.double("reloads"), atFit.double("reloads"), "a zoom did not re-set the drawing: \(zoomed.raw)")
    let active = zoomed.int("active")
    rect = pageRect(zoomed)
    MultiTouch.drag(from: CGPoint(x: rect.midX - 60, y: rect.midY), to: CGPoint(x: rect.midX + 60, y: rect.midY), duration: 0.35, settle: 0.6)
    let r = try readout(where: { $0.int("active") == active && $0.strokes >= 1 && !$0.strokeActive && $0.double("inkScreen") > atFit.double("inkScreen") * 1.3 }, "a line zoomed in")
    log("scanned page line zoomed", r)
    XCTAssertEqual(r.double("inkPage"), reference.double("inkPage"), accuracy: 0.06 * reference.double("inkPage"),
                   "zoomed in, the scanned page still records the page width of page 1: \(r.raw)")
  }
}
