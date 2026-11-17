import XCTest

/// "Every time I write, the note's contents flash": writing → debounced local
/// save → list/preview refresh → (failed) push must never re-render the page.
/// A PencilKit page re-renders wholesale in exactly two ways — its drawing is
/// replaced programmatically (`reloads=` in the gesture readout:
/// `HnotePageView.drawingReloadCount`) or its canvas leaves and re-enters a
/// window, e.g. a SwiftUI re-mount (`mounts=`). Both must stay put across
/// several write/save/push cycles.
final class WriteStabilityTests: XCTestCase {
  private func counters(_ app: XCUIApplication) -> (reloads: Int, mounts: Int, strokes: Int)? {
    let label = app.staticTexts["gesture-readout"].label
    var values: [String: Int] = [:]
    for part in label.split(separator: " ") {
      let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
      if kv.count == 2, let n = Int(kv[1]) { values[kv[0]] = n }
    }
    guard let reloads = values["reloads"], let mounts = values["mounts"], let strokes = values["strokes"] else { return nil }
    return (reloads, mounts, strokes)
  }

  private func waitForCounters(_ app: XCUIApplication, _ what: String, timeout: TimeInterval = 10, _ ok: ((reloads: Int, mounts: Int, strokes: Int)) -> Bool) -> (reloads: Int, mounts: Int, strokes: Int)? {
    let deadline = Date().addingTimeInterval(timeout)
    var last = counters(app)
    while Date() < deadline {
      if let c = last, ok(c) { return c }
      Thread.sleep(forTimeInterval: 0.25)
      last = counters(app)
    }
    XCTFail("\(what): \(app.staticTexts["gesture-readout"].label)")
    return nil
  }

  func testWritingAndSavingNeverReRendersThePage() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_RESET", "1"]
    app.launch()
    XCTAssertTrue(app.buttons["new-notebook-button"].waitForExistence(timeout: 10))
    app.buttons["new-notebook-button"].tap()
    let create = app.buttons["create-button"]
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    create.tap()
    let ink = app.buttons["test-ink-button"]
    XCTAssertTrue(ink.waitForExistence(timeout: 10))

    guard let start = waitForCounters(app, "the readout reports the page's counters", { $0.mounts >= 1 }) else { return }
    let saved = app.descendants(matching: .any).matching(identifier: "save-state").firstMatch
    for round in 1...3 {
      ink.tap()
      guard waitForCounters(app, "stroke \(round) lands", { $0.strokes >= start.strokes + round }) != nil else { return }
      // The debounced save runs (export, preview, repo write, list refresh, push schedule).
      expectation(for: NSPredicate(format: "label == %@", "saved"), evaluatedWith: saved)
      waitForExpectations(timeout: 10)
    }
    // Past the push debounce: the (refused) push and its status change land too.
    Thread.sleep(forTimeInterval: 6.5)
    guard let end = counters(app) else { return XCTFail("no readout") }
    XCTAssertEqual(end.strokes, start.strokes + 3)
    XCTAssertEqual(end.reloads, start.reloads, "writing/saving replaced the page's drawing (a full re-render): \(app.staticTexts["gesture-readout"].label)")
    XCTAssertEqual(end.mounts, start.mounts, "writing/saving re-mounted the canvas (a full re-render): \(app.staticTexts["gesture-readout"].label)")
  }

  // MARK: - Infinite canvas (round 4)

  /// One `key=value` field of the gesture readout, as text.
  private func field(_ app: XCUIApplication, _ key: String) -> String? {
    app.staticTexts["gesture-readout"].label.split(separator: " ")
      .first { $0.hasPrefix(key + "=") }
      .map { String($0.dropFirst(key.count + 1)) }
  }

  private func size(_ app: XCUIApplication, _ key: String) -> CGSize? {
    guard let parts = field(app, key)?.split(separator: "x"), parts.count == 2,
          let w = Double(parts[0]), let h = Double(parts[1]) else { return nil }
    return CGSize(width: w, height: h)
  }

  /// Blue ink pixels inside `rect` (points) of a screenshot of the app.
  private func inkPixels(_ app: XCUIApplication, in rect: CGRect) -> Int {
    let image = app.screenshot().image
    guard let cg = image.cgImage else { return 0 }
    let scale = CGFloat(cg.width) / image.size.width
    let w = cg.width, h = cg.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    let px = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
      .intersection(CGRect(x: 0, y: 0, width: w, height: h))
    var count = 0
    for y in stride(from: Int(px.minY), to: Int(px.maxY), by: 2) {
      for x in stride(from: Int(px.minX), to: Int(px.maxX), by: 2) {
        let i = (y * w + x) * 4
        if Int(data[i + 2]) - Int(data[i]) > 60 { count += 1 }
      }
    }
    return count
  }

  /// "Infinite notes glitch when you write: the contents disappear, then
  /// reappear." The infinite window is several screens on a side, and PencilKit
  /// draws a stroke in progress — with the page's existing ink — through a Metal
  /// drawable the size of the PKCanvasView; at that size it got none ("No
  /// drawable available; skipping frame") and the ink vanished until the Pencil
  /// lifted. The canvas is now viewport-sized (`HnotePageView.setCanvasVisibleRect`).
  /// Writing — including strokes that run off the screen and grow the canvas's
  /// content bounds — and saving must never reload the drawing, re-mount the
  /// canvas, leave part of the view outside PencilKit's surface, or lose ink.
  func testWritingOnAnInfiniteCanvasNeverHidesTheInk() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_RESET", "1", "-hnote.pencilSeen", "0"]
    app.launch()
    XCTAssertTrue(app.buttons["new-notebook-button"].waitForExistence(timeout: 10))
    app.buttons["new-notebook-button"].tap()
    let toggle = app.descendants(matching: .any).matching(identifier: "infinite-toggle").firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    toggle.tap()
    app.buttons["create-button"].tap()
    XCTAssertTrue(app.buttons["test-ink-button"].waitForExistence(timeout: 10))
    // Blue ink, so the screenshot can count it.
    app.buttons.matching(identifier: "color-swatch").matching(NSPredicate(format: "label == 'blue'")).firstMatch.revealInToolbarAndTap(app)

    guard let start = waitForCounters(app, "the readout reports the canvas's counters", { $0.mounts >= 1 }) else { return }
    let canvasFrame = app.descendants(matching: .any).matching(identifier: "hnote-canvas").firstMatch.frame
    let area = canvasFrame.insetBy(dx: 30, dy: 60)
    let saved = app.descendants(matching: .any).matching(identifier: "save-state").firstMatch

    func checkSurface(_ when: String) {
      let readout = app.staticTexts["gesture-readout"].label
      XCTAssertEqual(field(app, "covers"), "1", "\(when): part of the view is outside PencilKit's surface: \(readout)")
      guard let canvas = size(app, "canvas"), let viewport = size(app, "viewport") else { return XCTFail("no canvas/viewport in \(readout)") }
      XCTAssertLessThanOrEqual(canvas.width, viewport.width * 2, "\(when): the PencilKit surface is window-sized again: \(readout)")
      XCTAssertLessThanOrEqual(canvas.height, viewport.height * 2, "\(when): the PencilKit surface is window-sized again: \(readout)")
    }
    checkSurface("opened")

    var ink = inkPixels(app, in: canvasFrame)
    let strokes: [(CGPoint, CGPoint)] = [
      (CGPoint(x: area.minX + 40, y: area.minY + 80), CGPoint(x: area.maxX - 40, y: area.minY + 140)),
      (CGPoint(x: area.minX + 40, y: area.minY + 220), CGPoint(x: area.maxX - 40, y: area.minY + 280)),
      // Off the bottom-right and the top-left of the screen: the content's
      // extent grows past the viewport (and the canvas's previous bounds).
      (CGPoint(x: area.midX, y: area.midY), CGPoint(x: canvasFrame.maxX + 40, y: canvasFrame.maxY + 60)),
      (CGPoint(x: area.midX - 60, y: area.midY - 40), CGPoint(x: canvasFrame.minX - 40, y: canvasFrame.minY - 20)),
      (CGPoint(x: area.minX + 40, y: area.maxY - 80), CGPoint(x: area.maxX - 40, y: area.maxY - 140)),
    ]
    for (index, stroke) in strokes.enumerated() {
      let round = index + 1
      MultiTouch.drag(from: stroke.0, to: stroke.1, duration: 0.6, settle: 0.3)
      guard waitForCounters(app, "stroke \(round) lands", { $0.strokes >= start.strokes + round }) != nil else { return }
      checkSurface("after stroke \(round)")
      let now = inkPixels(app, in: canvasFrame)
      XCTAssertGreaterThan(now, ink, "stroke \(round): the canvas shows less ink than before it (ink hidden): \(app.staticTexts["gesture-readout"].label)")
      ink = now
      expectation(for: NSPredicate(format: "label == %@", "saved"), evaluatedWith: saved)
      waitForExpectations(timeout: 10)
      checkSurface("after save \(round)")
      XCTAssertGreaterThanOrEqual(inkPixels(app, in: canvasFrame), ink, "save \(round) hid ink: \(app.staticTexts["gesture-readout"].label)")
    }
    Thread.sleep(forTimeInterval: 6.5)
    guard let end = counters(app) else { return XCTFail("no readout") }
    XCTAssertEqual(end.strokes, start.strokes + strokes.count)
    XCTAssertEqual(end.reloads, start.reloads, "writing/saving replaced the canvas's drawing (a full re-render): \(app.staticTexts["gesture-readout"].label)")
    XCTAssertEqual(end.mounts, start.mounts, "writing/saving re-mounted the canvas: \(app.staticTexts["gesture-readout"].label)")
    checkSurface("at rest")
    XCTAssertGreaterThanOrEqual(inkPixels(app, in: canvasFrame), ink, "the ink faded after the push: \(app.staticTexts["gesture-readout"].label)")
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "infinite-after-writing"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  // MARK: - High zoom (round 5)

  /// Blue ink pixels of a screenshot inside `rect` (points), as a set of
  /// sampled pixel indices, so two screenshots can be compared pixel by pixel.
  private func inkMask(_ image: UIImage, in rect: CGRect) -> Set<Int> {
    guard let cg = image.cgImage else { return [] }
    let scale = CGFloat(cg.width) / image.size.width
    let w = cg.width, h = cg.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    let px = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
      .intersection(CGRect(x: 0, y: 0, width: w, height: h))
    var mask = Set<Int>()
    for y in stride(from: Int(px.minY), to: Int(px.maxY), by: 2) {
      for x in stride(from: Int(px.minX), to: Int(px.maxX), by: 2) {
        let i = (y * w + x) * 4
        if Int(data[i + 2]) - Int(data[i]) > 60 { mask.insert(y * w + x) }
      }
    }
    return mask
  }

  private func zoom(_ app: XCUIApplication) -> Double { field(app, "zoom").flatMap(Double.init) ?? 0 }

  /// "Writing is great when not too zoomed in, but past a certain zoom the
  /// content moves while I write a stroke and comes back when I finish."
  /// Zooms all the way in (the 5× ceiling), then writes: while each stroke is
  /// still in progress the existing ink must be exactly where it was (no
  /// moved or missing pixels) and the document offset unchanged; after the
  /// lift no drawing reload or canvas re-mount, and the PencilKit surface
  /// stays viewport-sized (its Metal drawable within the GPU's limits).
  private func writeAtMaximumZoom(infinite: Bool) throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_RESET", "1", "-hnote.pencilSeen", "0"]
    app.launch()
    XCTAssertTrue(app.buttons["new-notebook-button"].waitForExistence(timeout: 10))
    app.buttons["new-notebook-button"].tap()
    if infinite {
      let toggle = app.descendants(matching: .any).matching(identifier: "infinite-toggle").firstMatch
      XCTAssertTrue(toggle.waitForExistence(timeout: 5))
      toggle.tap()
    }
    app.buttons["create-button"].tap()
    XCTAssertTrue(app.buttons["test-ink-button"].waitForExistence(timeout: 10))
    app.buttons.matching(identifier: "color-swatch").matching(NSPredicate(format: "label == 'blue'")).firstMatch.revealInToolbarAndTap(app)
    guard waitForCounters(app, "the readout reports the canvas's counters", { $0.mounts >= 1 }) != nil else { return }

    let canvasFrame = app.descendants(matching: .any).matching(identifier: "hnote-canvas").firstMatch.frame
    let area = canvasFrame.insetBy(dx: 60, dy: 120)
    var centre = CGPoint(x: area.midX, y: area.midY)
    if !infinite, let top = Double(field(app, "pageTop") ?? ""), let width = Double(field(app, "pageWidth") ?? "") {
      // Paged: pinch over the PAGE. At the fit it hangs from the tool bar and
      // on a phone ends near the canvas's middle, so a pinch at the canvas
      // centre put a finger off the page — under `.anyInput` the finger on the
      // page then inked instead of zooming (this failed on main, Xcode 27.2).
      centre.y = canvasFrame.minY + CGFloat(top + width * 11 / 8.5 / 2)
    }
    // Pinch in until the zoom reaches its 5× ceiling (each pinch ≈ 2.5×).
    for _ in 0..<6 where zoom(app) < 4.99 {
      MultiTouch.pinch(at: centre, from: 120, to: 300)
    }
    XCTAssertEqual(zoom(app), 5, accuracy: 0.01, "could not zoom to the maximum: \(app.staticTexts["gesture-readout"].label)")

    func checkSurface(_ when: String) {
      let readout = app.staticTexts["gesture-readout"].label
      XCTAssertEqual(field(app, "covers"), "1", "\(when): part of the view is outside PencilKit's surface: \(readout)")
      guard let canvas = size(app, "canvas"), let viewport = size(app, "viewport") else { return XCTFail("no canvas/viewport in \(readout)") }
      XCTAssertLessThanOrEqual(canvas.width, viewport.width * 2, "\(when): the PencilKit surface is page/window-sized at max zoom: \(readout)")
      XCTAssertLessThanOrEqual(canvas.height, viewport.height * 2, "\(when): the PencilKit surface is page/window-sized at max zoom: \(readout)")
    }
    checkSurface("zoomed to the maximum")

    // Ink on screen to watch.
    let saved = app.descendants(matching: .any).matching(identifier: "save-state").firstMatch
    guard let first = counters(app) else { return XCTFail("no readout") }
    let base: [(CGPoint, CGPoint)] = [
      (CGPoint(x: area.minX, y: area.minY + 40), CGPoint(x: area.maxX, y: area.minY + 90)),
      (CGPoint(x: area.minX, y: area.maxY - 90), CGPoint(x: area.maxX, y: area.maxY - 40)),
    ]
    for (index, stroke) in base.enumerated() {
      MultiTouch.drag(from: stroke.0, to: stroke.1, duration: 0.5, settle: 0.3)
      guard waitForCounters(app, "base stroke \(index + 1) lands", { $0.strokes >= first.strokes + index + 1 }) != nil else { return }
    }
    expectation(for: NSPredicate(format: "label == %@", "saved"), evaluatedWith: saved)
    waitForExpectations(timeout: 10)

    guard let start = counters(app) else { return XCTFail("no readout") }
    let offset = field(app, "offset")
    let strokes: [(CGPoint, CGPoint)] = [
      (CGPoint(x: area.minX + 40, y: area.midY - 60), CGPoint(x: area.maxX - 40, y: area.midY - 20)),
      (CGPoint(x: area.midX, y: area.minY + 140), CGPoint(x: area.midX + 80, y: area.maxY - 140)),
      (CGPoint(x: area.maxX - 40, y: area.midY + 40), CGPoint(x: area.minX + 40, y: area.midY + 80)),
    ]
    for (index, stroke) in strokes.enumerated() {
      let round = index + 1
      let before = inkMask(app.screenshot().image, in: canvasFrame)
      XCTAssertGreaterThan(before.count, 50, "stroke \(round): no ink on screen to watch")
      // The stroke draws for 0.5 s, then the finger rests on the glass (the
      // stroke still in progress) while the screen is looked at.
      var finger = MultiTouch.Finger(start: stroke.0, lift: 0)
      finger.move(to: stroke.1, over: 0.5)
      finger.hold(until: 2.5)
      var during: UIImage?
      var duringReadout = ""
      MultiTouch.perform([finger], settle: 0.3, during: [(1.4, {
        during = XCUIScreen.main.screenshot().image
        duringReadout = app.staticTexts["gesture-readout"].label
      })])
      guard let during else { return XCTFail("stroke \(round): no screenshot mid-stroke") }
      let mid = inkMask(during, in: canvasFrame)
      let kept = before.intersection(mid).count
      let shot = XCTAttachment(image: during)
      shot.name = "\(infinite ? "infinite" : "paged")-max-zoom-mid-stroke-\(round)"
      shot.lifetime = .keepAlways
      add(shot)
      XCTAssertTrue(duringReadout.contains("stroke=true"), "stroke \(round): the readout was not taken mid-stroke: \(duringReadout)")
      XCTAssertGreaterThanOrEqual(Double(kept), Double(before.count) * 0.97,
        "stroke \(round): mid-stroke only \(kept) of \(before.count) ink pixels are where they were (content moved or vanished): \(duringReadout)")
      XCTAssertTrue(duringReadout.contains("offset=\(offset ?? "?") "), "stroke \(round): the document moved mid-stroke: \(duringReadout)")
      guard waitForCounters(app, "stroke \(round) lands", { $0.strokes >= start.strokes + round }) != nil else { return }
      XCTAssertEqual(field(app, "offset"), offset, "stroke \(round): the document moved: \(app.staticTexts["gesture-readout"].label)")
      let after = inkMask(app.screenshot().image, in: canvasFrame)
      XCTAssertGreaterThanOrEqual(Double(before.intersection(after).count), Double(before.count) * 0.97, "stroke \(round): ink moved after the lift")
      checkSurface("after stroke \(round)")
    }
    expectation(for: NSPredicate(format: "label == %@", "saved"), evaluatedWith: saved)
    waitForExpectations(timeout: 10)
    guard let end = counters(app) else { return XCTFail("no readout") }
    XCTAssertEqual(end.reloads, start.reloads, "writing at max zoom replaced the drawing: \(app.staticTexts["gesture-readout"].label)")
    XCTAssertEqual(end.mounts, start.mounts, "writing at max zoom re-mounted the canvas: \(app.staticTexts["gesture-readout"].label)")
    XCTAssertEqual(zoom(app), 5, accuracy: 0.01)
  }

  func testWritingOnAPageAtMaximumZoomNeverMovesTheInk() throws { try writeAtMaximumZoom(infinite: false) }
  func testWritingOnAnInfiniteCanvasAtMaximumZoomNeverMovesTheInk() throws { try writeAtMaximumZoom(infinite: true) }

}
