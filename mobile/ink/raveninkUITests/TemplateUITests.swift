import XCTest
import UIKit

/// Page templates in the running app: the picker switches the current page's template, and the
/// ruling sits where the page's own units say it does, at the opening zoom and zoomed in. Pixels
/// come from a screenshot; the camera from the `ink-readout` label (as in GestureMatrixTests).
final class TemplateUITests: XCTestCase {
  typealias Readout = GestureMatrixTests.Readout

  // The notebook's geometry in page units (Document.swift, NotebookLayout.swift).
  static let pageWidth = 612.0
  static let pageHeight = 792.0
  static let pageGap = 18.0
  static let topPadding = 20.0
  static let pitch = pageWidth / 37.4

  var app: XCUIApplication!

  override func setUp() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
  }

  // MARK: Helpers

  func launch(template: String, pages: Int = 3, start: String = "top") throws -> Readout {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_PAGES", "\(pages)", "-RAVENINK_START", start, "-RAVENINK_TEMPLATE", template]
    app.launch()
    return try readout(where: { $0.phase == "idle" && $0.viewport.width > 0 }, "the notebook opens")
  }

  func field(_ r: Readout, _ key: String) -> String? {
    for part in r.raw.split(separator: " ") {
      let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
      if kv.count == 2, kv[0] == key { return kv[1] }
    }
    return nil
  }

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
    throw NSError(domain: "InkTemplates", code: 1, userInfo: [NSLocalizedDescriptionKey: what])
  }

  /// Opens the picker and chooses `label` ("grid light", ...).
  func pick(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
    let picker = app.buttons["template-picker"]
    XCTAssertTrue(picker.waitForExistence(timeout: 5), "the template picker is on screen", file: file, line: line)
    picker.tap()
    let item = app.buttons[label].firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 5), "the picker lists \(label)", file: file, line: line)
    item.tap()
  }

  /// Gray levels (0...255) of the app's screenshot, row by row; `scale` pixels per view point.
  struct Shot {
    let width: Int, height: Int, scale: Double
    let gray: [Double]

    init(_ app: XCUIApplication, viewport: CGSize) throws {
      let image = try XCTUnwrap(app.screenshot().image.cgImage)
      width = image.width
      height = image.height
      scale = Double(image.width) / Double(viewport.width)
      var bytes = [UInt8](repeating: 0, count: width * height * 4)
      let space = CGColorSpaceCreateDeviceRGB()
      let context = try XCTUnwrap(CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      gray = (0..<(width * height)).map { i in (Double(bytes[i * 4]) + Double(bytes[i * 4 + 1]) + Double(bytes[i * 4 + 2])) / 3 }
    }

    func at(x: Double, y: Double) -> Double {
      let px = min(max(Int(x * scale), 0), width - 1), py = min(max(Int(y * scale), 0), height - 1)
      return gray[py * width + px]
    }

    /// The darkness/brightness profile (|value - fill|) along a line, from `from` to `to` view
    /// points, as (position in view points, deviation).
    func profile(alongY column: Double, from: Double, to: Double, fill: Double) -> [(Double, Double)] {
      stride(from: from, to: to, by: 1 / scale).map { ($0 + 0.5 / scale, abs(at(x: column, y: $0 + 0.5 / scale) - fill)) }
    }

    func profile(alongX row: Double, from: Double, to: Double, fill: Double) -> [(Double, Double)] {
      stride(from: from, to: to, by: 1 / scale).map { ($0 + 0.5 / scale, abs(at(x: $0 + 0.5 / scale, y: row) - fill)) }
    }
  }

  /// Weighted centre and strongest deviation of a profile.
  func centre(of profile: [(Double, Double)]) -> (position: Double, peak: Double) {
    let weight = profile.reduce(0) { $0 + $1.1 }
    guard weight > 0 else { return (.nan, 0) }
    return (profile.reduce(0) { $0 + $1.0 * $1.1 } / weight, profile.map(\.1).max() ?? 0)
  }

  /// View y of horizontal ruling line `k` of page `page` (page index from 0).
  func lineViewY(_ r: Readout, page: Int, k: Int) -> Double {
    let y = Self.topPadding + Double(page) * (Self.pageHeight + Self.pageGap) + Double(k) * Self.pitch
    return (y - Double(r.centre.y)) * r.zoom + Double(r.viewport.height) / 2 + Double(r.origin.y)
  }

  func lineViewX(_ r: Readout, k: Int) -> Double {
    // Page units start at the page's left edge (the readout's centre x is 306 at the fit).
    (Double(k) * Self.pitch - Double(r.centre.x)) * r.zoom + Double(r.viewport.width) / 2 + Double(r.origin.x)
  }

  /// The ruling line nearest the screen's middle: (k, view y) for page 0, and a column between two
  /// vertical lines (view x) away from the picker.
  func probe(_ r: Readout) -> (k: Int, y: Double, columnX: Double, j: Int, x: Double, rowY: Double) {
    // The page under the screen's centre (page 0 on an iPad at the fit; page 1 on an iPhone, whose
    // screen is taller than a page), and the ruling line nearest the centre on it.
    let step = Self.pageHeight + Self.pageGap
    let page = max(Int(((Double(r.centre.y) - Self.topPadding) / step).rounded(.down)), 0)
    let pageY = Double(r.centre.y) - Self.topPadding - Double(page) * step
    let k = min(max(Int((pageY / Self.pitch).rounded()), 1), Int(Self.pageHeight / Self.pitch) - 1)
    let j = Int((Double(r.centre.x) / Self.pitch).rounded())
    let y = lineViewY(r, page: page, k: k)
    let x = lineViewX(r, k: j)
    let half = Self.pitch * r.zoom / 2
    return (k, y, x + half, j, x, y + half)
  }

  // MARK: Tests

  func testSwitchingTemplatesPutsTheRulingAtItsPageUnitPositionAtTwoZooms() throws {
    let blank = try launch(template: "blank")
    XCTAssertEqual(field(blank, "template"), "blank")
    let light = 255.0

    // Blank: nothing where a line would be.
    let flat = try Shot(app, viewport: blank.viewport)
    var p = probe(blank)
    var window = 0.4 * Self.pitch * blank.zoom
    XCTAssertLessThan(centre(of: flat.profile(alongY: p.columnX, from: p.y - window, to: p.y + window, fill: light)).peak, 3, "a blank page has no ruling")

    // Grid light, at the opening zoom: the horizontal line k sits at its page-unit position.
    pick("grid light")
    let grid = try readout(where: { self.field($0, "template") == "grid" && $0.phase == "idle" }, "the page takes the grid template")
    XCTAssertEqual(field(grid, "newtemplate"), "grid", "and so do pages added from now on")
    let fit = grid.zoom
    var shot = try Shot(app, viewport: grid.viewport)
    p = probe(grid)
    window = 0.4 * Self.pitch * grid.zoom
    var found = centre(of: shot.profile(alongY: p.columnX, from: p.y - window, to: p.y + window, fill: light))
    XCTAssertGreaterThan(found.peak, 12, "a horizontal ruling line is on screen (zoom \(grid.zoom))")
    XCTAssertEqual(found.position, p.y, accuracy: 1.0, "line \(p.k) is at its page-unit position, y = \(p.y) (zoom \(grid.zoom))")
    var across = centre(of: shot.profile(alongX: p.rowY, from: p.x - window, to: p.x + window, fill: light))
    XCTAssertGreaterThan(across.peak, 12, "and a vertical one")
    XCTAssertEqual(across.position, p.x, accuracy: 1.0, "line \(p.j) is at its page-unit position, x = \(p.x)")

    // Zoomed in: the same rule at another zoom.
    MultiTouch.pinch(at: grid.screenCentre, from: 80, to: 220, settle: 1.2)
    let zoomed = try readout(where: { $0.phase == "idle" && $0.zoom > fit * 1.5 }, "zoomed in")
    shot = try Shot(app, viewport: zoomed.viewport)
    p = probe(zoomed)
    window = 0.4 * Self.pitch * zoomed.zoom
    found = centre(of: shot.profile(alongY: p.columnX, from: p.y - window, to: p.y + window, fill: light))
    XCTAssertGreaterThan(found.peak, 12, "a horizontal ruling line is on screen (zoom \(zoomed.zoom))")
    XCTAssertEqual(found.position, p.y, accuracy: 1.0, "line \(p.k) is at its page-unit position, y = \(p.y) (zoom \(zoomed.zoom))")
    across = centre(of: shot.profile(alongX: p.rowY, from: p.x - window, to: p.x + window, fill: light))
    XCTAssertEqual(across.position, p.x, accuracy: 1.0, "line \(p.j) is at its page-unit position, x = \(p.x)")
  }

  func testThePickerOffersRavenhsFourTemplates() throws {
    _ = try launch(template: "blank")
    let picker = app.buttons["template-picker"]
    XCTAssertTrue(picker.waitForExistence(timeout: 5))
    picker.tap()
    for label in ["blank light", "grid light", "blank dark", "grid dark"] {
      XCTAssertTrue(app.buttons[label].firstMatch.waitForExistence(timeout: 5), "the picker lists \(label)")
    }
    XCTAssertFalse(app.buttons["lined light"].exists, "lined is not offered (ravenh hides it)")
    XCTAssertFalse(app.buttons["lined dark"].exists, "lined is not offered (ravenh hides it)")
  }

  func testLinedHasHorizontalRulesOnlyAndDarkIsDark() throws {
    // Not in the picker (as in ravenh), but a lined page still draws: start from it.
    let lined = try launch(template: "lined-dark")
    XCTAssertEqual(field(lined, "template"), "lined-dark")
    let shot = try Shot(app, viewport: lined.viewport)
    let dark = 0x2B * 1.0
    let p = probe(lined)
    let window = 0.4 * Self.pitch * lined.zoom
    XCTAssertEqual(shot.at(x: p.columnX, y: p.y + 2 * window), dark, accuracy: 3, "a dark page is #2b2b2b between the lines")
    let horizontal = centre(of: shot.profile(alongY: p.columnX, from: p.y - window, to: p.y + window, fill: dark))
    XCTAssertGreaterThan(horizontal.peak, 12, "lined: a horizontal rule")
    XCTAssertEqual(horizontal.position, p.y, accuracy: 1.0)
    // Where a grid would have a vertical line, a lined page has none.
    let vertical = centre(of: shot.profile(alongX: p.rowY, from: p.x - window, to: p.x + window, fill: dark))
    XCTAssertLessThan(vertical.peak, 3, "lined: no vertical rule")
  }

  /// Gray level at page point (x, y) of the screenshot.
  func gray(_ shot: Shot, _ r: Readout, pageX: Double, notebookY: Double) -> Double {
    let v = r.viewPoint(of: CGPoint(x: pageX, y: notebookY))
    return shot.at(x: Double(v.x), y: Double(v.y))
  }

  /// Slow drags (resting before each lift, so no fling) until the end of the notebook is at the
  /// bottom of the screen, never past it: no pull, whatever the screen's height.
  func scrollToTheEnd() throws -> Readout {
    var r = try readout(where: { $0.phase == "idle" }, "at rest")
    for _ in 0..<6 {
      let visibleBottom = Double(r.centre.y) + Double(r.viewport.height) / 2 / r.zoom
      let remaining = (Double(r.content.height) - visibleBottom) * r.zoom
      if remaining < 8 { break }
      let d = min(remaining - 4, Double(r.viewport.height) * 0.6)
      let x = r.viewport.width / 2
      var drag = MultiTouch.Finger(start: CGPoint(x: x, y: r.viewport.height * 0.8), lift: 0)
      drag.move(to: CGPoint(x: x, y: r.viewport.height * 0.8 - d), over: 0.7)
      drag.hold(until: 1.0)
      MultiTouch.perform([drag], settle: 1.0)
      r = try readout(where: { $0.phase == "idle" }, "the drag settles")
    }
    return r
  }

  func testPullToAddUsesTheTemplateLastPicked() throws {
    _ = try launch(template: "blank", pages: 3)
    // The pick sets the page in the middle of the screen (page 0 on an iPad, 1 on an iPhone) and
    // the new-page template; the last page (2) stays blank.
    pick("grid dark")
    _ = try readout(where: { self.field($0, "newtemplate") == "grid-dark" && $0.phase == "idle" }, "the new-page template is grid dark")
    let end = try scrollToTheEnd()
    XCTAssertEqual(end.pages, 3, "no page added on the way down")
    let between = (Double(Int(306 / Self.pitch)) + 0.5) * Self.pitch
    let lastPageTop = Self.topPadding + 2 * (Self.pageHeight + Self.pageGap)
    var shot = try Shot(app, viewport: end.viewport)
    XCTAssertEqual(gray(shot, end, pageX: between, notebookY: lastPageTop + Self.pageHeight - 2.5 * Self.pitch), 255, accuracy: 3, "the last page is still blank light")
    // Pull past the end and hold: a fourth page, in the template last picked, not the last page's.
    let x = end.viewport.width / 2
    var pull = MultiTouch.Finger(start: CGPoint(x: x, y: end.viewport.height * 0.8), lift: 0)
    pull.move(to: CGPoint(x: x, y: end.viewport.height * 0.8 - 320), over: 0.8)
    pull.hold(until: 1.3)
    MultiTouch.perform([pull], settle: 0.5)
    let added = try readout(where: { $0.pages == 4 && $0.phase == "idle" }, "a fourth page is added", timeout: 12)
    // The new page is in view after the glide: sample its paper between two ruling lines.
    let newTop = Self.topPadding + 3 * (Self.pageHeight + Self.pageGap)
    let visibleTop = Double(added.centre.y) - Double(added.viewport.height) / 2 / added.zoom
    let k = Double(Int((max(newTop, visibleTop) - newTop) / Self.pitch) + 1)
    shot = try Shot(app, viewport: added.viewport)
    XCTAssertEqual(gray(shot, added, pageX: between, notebookY: newTop + (k + 0.5) * Self.pitch), 0x2B, accuracy: 3, "the new page is grid dark, the template last picked")
  }
}
