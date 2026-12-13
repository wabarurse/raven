import XCTest
import UIKit

/// Shared by the UI test classes: launching ravenink with flags, polling the `ink-readout` label
/// (`DiagnosticsSnapshot.readout`: camera, notebook, movement, frame statistics and what the ink
/// renderer drew) and the frame-budget assertion.
///
/// Frame budgets (override with RAVENINK_FRAME_BUDGET_MS / RAVENINK_WORK_BUDGET_MS, passed to the
/// test runner as TEST_RUNNER_RAVENINK_...):
///   - worst gap between two frames of a run: 50 ms on the simulator (3 slots at 60 Hz); on the
///     iPad Pro use 12 (1.5 slots at 120 Hz).
///   - worst CPU time per frame: 25 ms on the simulator; on the iPad use 5.

class InkTestCase: XCTestCase {
  struct Readout {
    var zoom = 1.0
    var fit = 1.0
    var maxZoom = 1.0
    var centre = CGPoint.zero
    var viewport = CGSize.zero
    /// Where the notebook's view starts on the screen (the app's rows sit above it): view points plus this are screen points.
    var origin = CGPoint.zero
    var content = CGSize.zero
    var pages = 0
    var phase = ""
    var pull = 0.0
    var frames = 0
    var worstMs = 0.0
    var workMs = 0.0
    var dropped = 0
    var strokes = 0
    var segments = 0
    var drawn = 0
    var gpuBytes = 0
    var penCpuMs = 0.0
    var penWorstCpuMs = 0.0
    var touchToPresentMs = 0.0
    var undo = 0
    var redo = 0
    var saves = 0
    var pen = ""
    var eraserBatches = 0
    var eraserCpuMs = 0.0
    var eraserWorstCpuMs = 0.0
    var eraserCut = 0
    var eraserRemoved = 0
    var eraserFragments = 0
    var dead = 0
    var rebuilds = 0
    var edits = 0
    var eraserSetting = ""
    var selected = 0
    var selLifted = false
    var selLayer = 0
    /// The selection's box in notebook units (x, y, width, height); nil when nothing is selected.
    var selBox: CGRect?
    var liftMs = 0.0
    var dragMs = 0.0
    var dragWorstMs = 0.0
    var dropMs = 0.0
    var selectMs = 0.0
    var drops = 0
    /// Images: drawn this frame, drawn as placeholders, textures resident, their bytes, decodes under way, in the notebook, selected, files and
    /// their bytes on disk, the app's footprint in MB, pictures inserted and insert failures.
    var images = 0
    var imgPlaceholders = 0
    var imgTextures = 0
    var imgBytes = 0
    var imgPending = 0
    var imagesTotal = 0
    var selImages = 0
    var assetFiles = 0
    var assetBytes = 0
    var footprintMB = 0.0
    var imported = 0
    var importFailures = 0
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
        case "strokes": strokes = Int(kv[1]) ?? 0
        case "segments": segments = Int(kv[1]) ?? 0
        case "drawn": drawn = Int(kv[1]) ?? 0
        case "gpuBytes": gpuBytes = Int(kv[1]) ?? 0
        case "penCpuMs": penCpuMs = Double(kv[1]) ?? 0
        case "penWorstCpuMs": penWorstCpuMs = Double(kv[1]) ?? 0
        case "touchToPresentMs": touchToPresentMs = Double(kv[1]) ?? 0
        case "undo": undo = Int(kv[1]) ?? 0
        case "redo": redo = Int(kv[1]) ?? 0
        case "saves": saves = Int(kv[1]) ?? 0
        case "pen": pen = kv[1]
        case "eraser": eraserSetting = kv[1]
        case "eraserBatches": eraserBatches = Int(kv[1]) ?? 0
        case "eraserCpuMs": eraserCpuMs = Double(kv[1]) ?? 0
        case "eraserWorstCpuMs": eraserWorstCpuMs = Double(kv[1]) ?? 0
        case "eraserCut": eraserCut = Int(kv[1]) ?? 0
        case "eraserRemoved": eraserRemoved = Int(kv[1]) ?? 0
        case "eraserFragments": eraserFragments = Int(kv[1]) ?? 0
        case "dead": dead = Int(kv[1]) ?? 0
        case "rebuilds": rebuilds = Int(kv[1]) ?? 0
        case "edits": edits = Int(kv[1]) ?? 0
        case "selected": selected = Int(kv[1]) ?? 0
        case "selLifted": selLifted = kv[1] == "1"
        case "selLayer": selLayer = Int(kv[1]) ?? 0
        case "selBox":
          let p = kv[1].split(separator: ",").compactMap { Double($0) }
          selBox = p.count == 4 ? CGRect(x: p[0], y: p[1], width: p[2], height: p[3]) : nil
        case "liftMs": liftMs = Double(kv[1]) ?? 0
        case "dragMs": dragMs = Double(kv[1]) ?? 0
        case "dragWorstMs": dragWorstMs = Double(kv[1]) ?? 0
        case "dropMs": dropMs = Double(kv[1]) ?? 0
        case "selectMs": selectMs = Double(kv[1]) ?? 0
        case "drops": drops = Int(kv[1]) ?? 0
        case "images": images = Int(kv[1]) ?? 0
        case "imgPlaceholders": imgPlaceholders = Int(kv[1]) ?? 0
        case "imgTextures": imgTextures = Int(kv[1]) ?? 0
        case "imgBytes": imgBytes = Int(kv[1]) ?? 0
        case "imgPending": imgPending = Int(kv[1]) ?? 0
        case "imagesTotal": imagesTotal = Int(kv[1]) ?? 0
        case "selImages": selImages = Int(kv[1]) ?? 0
        case "assetFiles": assetFiles = Int(kv[1]) ?? 0
        case "assetBytes": assetBytes = Int(kv[1]) ?? 0
        case "footprintMB": footprintMB = Double(kv[1]) ?? 0
        case "imported": imported = Int(kv[1]) ?? 0
        case "importFailures": importFailures = Int(kv[1]) ?? 0
        case "origin": if let p = pair(",") { origin = CGPoint(x: p.0, y: p.1) }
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

    /// Where the page point `p` is on screen (screen points: the view's own plus where the view starts).
    func viewPoint(of p: CGPoint) -> CGPoint {
      CGPoint(x: (p.x - centre.x) * zoom + viewport.width / 2 + origin.x, y: (p.y - centre.y) * zoom + viewport.height / 2 + origin.y)
    }

    /// The page point under the screen point `v`.
    func pagePoint(under v: CGPoint) -> CGPoint {
      CGPoint(x: (v.x - origin.x - viewport.width / 2) / zoom + centre.x, y: (v.y - origin.y - viewport.height / 2) / zoom + centre.y)
    }

    /// The eraser's ring is up (a finger or Pencil is erasing).
    var ringUp: Bool { raw.contains("ring=1") }
    var menuUp: Bool { raw.contains("menu=1") }
    var cropping: Bool { raw.contains("cropping=1") }
    var shared: Bool { raw.contains("shared=1") }
    /// The crop window of the selected picture (fractions of the whole picture): x0, y0, x1, y1.
    var crop: [Double]? {
      raw.split(separator: " ").first { $0.hasPrefix("crop=") }.flatMap { token in
        let v = token.dropFirst(5).split(separator: ":").compactMap { Double($0) }
        return v.count == 4 ? v : nil
      }
    }
    var clipboardHasInk: Bool { raw.contains("clip=1") }
    var pasteOffered: Bool { raw.contains("pasteOffer=1") }
    var loopUp: Bool { raw.contains("loop=1") }
    /// The selection's box on the glass (view points).
    var selViewBox: CGRect? {
      guard let b = selBox else { return nil }
      let a = viewPoint(of: CGPoint(x: b.minX, y: b.minY)), c = viewPoint(of: CGPoint(x: b.maxX, y: b.maxY))
      return CGRect(x: a.x, y: a.y, width: c.x - a.x, height: c.y - a.y)
    }
    var tool: String { raw.split(separator: " ").first { $0.hasPrefix("tool=") }.map { String($0.dropFirst(5)) } ?? "" }
    var pageMidX: Double { content.width / 2 }
    var screenCentre: CGPoint { CGPoint(x: origin.x + viewport.width / 2, y: origin.y + viewport.height / 2) }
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
  func launch(pages: Int = 5, start: String = "top", extra: [String] = []) throws -> Readout {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_PAGES", "\(pages)", "-RAVENINK_START", start] + extra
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
        chromeBottom = Double(r.origin.y)
        viewWidth = Double(r.viewport.width)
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
  /// Pans with two fingers instead of one in `slowDrag` and `align` (a test that lets one finger draw sets it).
  var panWithTwoFingers = false

  func slowDrag(from: CGPoint, to: CGPoint, duration: TimeInterval = 0.7, rest: TimeInterval = 0.25, settle: TimeInterval = 0.6) {
    let gaps: [CGFloat] = panWithTwoFingers ? [-30, 30] : [0]
    let fingers = gaps.map { gap -> MultiTouch.Finger in
      var f = MultiTouch.Finger(start: CGPoint(x: from.x + gap, y: from.y), lift: 0)
      f.move(to: CGPoint(x: to.x + gap, y: to.y), over: duration)
      f.hold(until: duration + rest)
      return f
    }
    MultiTouch.perform(fingers, settle: settle)
  }

  func near(_ a: Double, _ b: Double, _ tolerance: Double, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a, b, accuracy: tolerance, message, file: file, line: line)
  }

  /// Page 1 is at y = 20 in the notebook (the layout's top padding).
  static let pageTop = 20.0
  /// Paper #2B2B2B, ink white.
  static let paper = 43.0 / 255

  struct Pixels {
    let width: Int
    let height: Int
    let data: [UInt8]
    /// The red channel, 0...1 (paper and ink are grey).
    func value(_ x: Int, _ y: Int) -> Double { Double(data[(y * width + x) * 4]) / 255 }
    func coverage(_ x: Int, _ y: Int) -> Double { min(max((value(x, y) - InkTestCase.paper) / (1 - InkTestCase.paper), 0), 1) }
  }

  func screenshot() throws -> Pixels {
    // The screenshot's pixels are in the device's portrait orientation; the UIImage carries the
    // interface orientation. Redraw it upright (as the user sees it) so landscape probes line up.
    let shot = XCUIScreen.main.screenshot().image
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.preferredRange = .standard
    let size = CGSize(width: shot.size.width * shot.scale, height: shot.size.height * shot.scale)
    let upright = UIGraphicsImageRenderer(size: size, format: format).image { _ in shot.draw(in: CGRect(origin: .zero, size: size)) }
    let image = try XCTUnwrap(upright.cgImage)
    let w = image.width, h = image.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let context = try XCTUnwrap(CGContext(
      data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return Pixels(width: w, height: h, data: data)
  }

  /// Waits until two screenshots a moment apart are the same (at most `timeout` seconds). The readout reports a rotation as soon
  /// as the app lays out for it, but the system then animates the window into place for about half a second: a screenshot
  /// in that time shows the app's (unchanged, correct) last frame rotated and scaled by the compositor, not what the user sees
  /// when it ends. (Measured on the iPad simulator: 0.48 s after the readout said landscape the frame count had not moved and
  /// the bars were missing from the screenshot; 0.55 s later, still the same frame, every bar was within 0.0 px of the camera.)
  func waitForStillScreen(timeout: TimeInterval = 4) throws {
    let deadline = Date().addingTimeInterval(timeout)
    var previous = try screenshot()
    while Date() < deadline {
      Thread.sleep(forTimeInterval: 0.25)
      let next = try screenshot()
      if next.width == previous.width && next.height == previous.height && next.data == previous.data { return }
      previous = next
    }
  }

  /// The app's rows end at this screen y (the notebook's view starts there) and the view is this wide: from the last readout read. A comparison of
  /// two pictures of the page skips them (the undo button's state changes between pictures).
  var chromeBottom = 0.0
  var viewWidth = 1.0

  func differingPixels(_ a: Pixels, _ b: Pixels, belowRow requested: Int, tolerance: Int = 1) -> Int {
    precondition(a.width == b.width && a.height == b.height)
    let top = max(requested, Int((chromeBottom + 4) * Double(a.width) / viewWidth))
    var count = 0
    for y in top..<a.height {
      for x in 0..<a.width {
        let i = (y * a.width + x) * 4
        if abs(Int(a.data[i]) - Int(b.data[i])) > tolerance || abs(Int(a.data[i + 1]) - Int(b.data[i + 1])) > tolerance || abs(Int(a.data[i + 2]) - Int(b.data[i + 2])) > tolerance { count += 1 }
      }
    }
    return count
  }

  /// Half the length of a horizontal test line through the screen centre: 150 points where the page is wide enough on
  /// screen (an iPad at the 0.65 fit: 542 pt), else 24 points less than half the page (an iPhone at the fit: 261 pt),
  /// so the stroke starts and ends on the page (a stroke that starts on the ground is not drawn).
  func lineHalf(_ r: Readout) -> CGFloat { min(150, CGFloat(r.content.width * r.zoom / 2) - 24) }

  // MARK: Moving to places

  /// Pans (one finger, no flick) until page point `page` is at view point `target`, as far as the
  /// notebook's edges allow.
  func align(_ page: CGPoint, to target: CGPoint) throws -> Readout {
    var r = try atRest("before aligning")
    var previousError = Double.infinity
    for _ in 0..<6 {
      let here = r.viewPoint(of: CGPoint(x: page.x, y: Self.pageTop + page.y))
      // The page can be moved sideways once it is wider than the screen. (At the fit it is 0.65 of
      // the screen's width, and a drag there only bands and springs back.)
      let canMoveSideways = r.content.width * r.zoom > r.viewport.width * 1.02
      var dx = canMoveSideways ? Double(target.x - here.x) : 0
      var dy = Double(target.y - here.y)
      let error = hypot(dx, dy)
      if error < 12 || error > previousError - 3 { break }
      previousError = error
      let vw = Double(r.viewport.width), vh = Double(r.viewport.height)
      dx = min(max(dx, -0.6 * vw), 0.6 * vw)
      dy = min(max(dy, -0.6 * vh), 0.6 * vh)
      let from = CGPoint(x: r.origin.x + vw / 2 - dx / 2, y: r.origin.y + vh / 2 - dy / 2)
      slowDrag(from: from, to: CGPoint(x: from.x + dx, y: from.y + dy), settle: 0.9)
      r = try atRest("aligned")
    }
    return r
  }

}

extension XCUIApplication {
  /// An element of a menu or a sheet by its label (what a SwiftUI menu entry is called is up to the system: button, menu item).
  func entry(_ label: String) -> XCUIElement {
    descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@ OR identifier == %@", label, label)).firstMatch
  }

  /// The notebook's menu: the title in the header (on a phone, the front tab's title). Rename, Draw with finger, Settings, Sync now, Debug.
  func openNotebookMenu() {
    let title = descendants(matching: .any)["title-button"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 8), "the notebook's menu button")
    title.tap()
  }

  /// Flips "Draw with finger" in the notebook's menu.
  func toggleFingerDraws() {
    openNotebookMenu()
    let item = entry("Draw with finger")
    XCTAssertTrue(item.waitForExistence(timeout: 5), "the finger switch is in the notebook's menu")
    item.tap()
  }

  /// A long press on the header's new-page button opens its choices; this taps one ("Template" opens a second menu: `then` taps its entry).
  func newPageChoice(_ label: String, then second: String? = nil) {
    let button = buttons["add-page-button"]
    XCTAssertTrue(button.waitForExistence(timeout: 8), "the new-page button")
    button.press(forDuration: 1.0)
    // (Case sensitive: the tool row's "image" button is not the menu's "Image".)
    let item = descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR identifier == %@", label, label)).firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 5), "the new-page menu offers \(label)")
    item.tap()
    if let second {
      let next = descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR identifier == %@", second, second)).firstMatch
      XCTAssertTrue(next.waitForExistence(timeout: 5), "and then \(second)")
      next.tap()
    }
  }

  func importPDFViaMenu() { newPageChoice("PDF") }
  func scanViaMenu() { newPageChoice("Scan") }

  /// Scrolls the tool row (it scrolls sideways on a phone) until `element` is on the screen, then returns it. A no-op where it already is.
  @discardableResult
  func revealInToolRow(_ element: XCUIElement) -> XCUIElement {
    let window = windows.firstMatch.frame
    for _ in 0..<6 {
      let f = element.frame
      // The scrolling part starts right of the tools (pen, eraser, lasso, image stay put): a size or a swatch left of that is under them, hidden.
      let image = buttons["image-button"]
      let left = image.exists && abs(image.frame.midY - f.midY) < 30 && element.identifier != "image-button" && !["pen-button", "eraser-button", "lasso-button"].contains(element.identifier)
        ? image.frame.maxX + 8 : window.minX + 4
      if f.minX >= left && f.maxX <= window.maxX - 4 { break }
      let y = f.midY
      let start = windows.firstMatch.coordinate(withNormalizedOffset: .zero)
      // Drag by what is missing (plus a margin), starting right of the tools, which stay put outside the row's scroll view; a fixed long drag overshot
      // the narrow scrolling part on a phone back and forth.
      let shift = f.maxX > window.maxX - 4 ? -(f.maxX - (window.maxX - 16)) : (left + 12 - f.minX)
      let from = shift < 0 ? window.width * 0.9 : max(left + 8, window.width * 0.55)
      let to = min(max(from + shift, left + 4), window.width - 2)
      start.withOffset(CGVector(dx: from, dy: y)).press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: to, dy: y)), withVelocity: 200, thenHoldForDuration: 0.3)
      Thread.sleep(forTimeInterval: 0.5)
    }
    return element
  }
}
