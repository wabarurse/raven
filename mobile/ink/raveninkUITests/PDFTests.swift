import XCTest
import UIKit

/// PDFs as pages, driven through the app. The document picker cannot be driven, so the app is started with `-RAVENINK_TEST_PDF n`: the toolbar's
/// pdf button then imports a PDF generated in code (n pages: Letter, A4 landscape, Letter turned a quarter, a page with a crop box, repeating;
/// every page red on its left half, blue on its right, a green square at its top-left corner as the PDF is before the turn) through the road a
/// picked file takes (read, measure, store by hash, insert after the page in the middle of the view, one undo step). "encrypted" is a PDF that
/// needs a password and "broken" bytes that are no PDF: both are refused with a message.
///
/// What these prove is the app's side: the pages land, in order and at their own sizes, centred in a notebook of mixed widths; the page is
/// drawn (colours read off the glass), sharp at a deep zoom (an edge a pixel or two wide), ink and the eraser and the lasso work on it, the eraser
/// never takes the PDF, undo takes the whole import out, a relaunch finds the pages (rasterised again from the stored file), and the add-page
/// pull after a PDF page makes a Letter page. The engine's frame-exact claims are in the render tests.
final class PDFTests: InkTestCase {
  static let red = (230, 26, 26), blue = (26, 26, 230), green = (26, 204, 26)
  static let pen = ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_PEN", "thickness=6,sensitivity=0,sharpness=0,color=FFFFFF"]

  override func setUp() {
    super.setUp()
    panWithTwoFingers = true
  }

  // MARK: Helpers

  func field(_ r: Readout, _ key: String) -> Double? {
    r.raw.split(separator: " ").first { $0.hasPrefix(key + "=") }.flatMap { Double($0.dropFirst(key.count + 1)) }
  }

  func text(_ r: Readout, _ key: String) -> String? {
    r.raw.split(separator: " ").first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
  }

  func quiet(_ r: Readout) -> Bool {
    r.phase == "idle" && field(r, "pdfPending") == 0 && field(r, "pdfWaiting") == 0
  }

  /// The pdf button, then until the pages are in, the view has settled on the first of them and its raster has landed.
  @discardableResult
  func importPDF(pages n: Int, timeout: TimeInterval = 40) throws -> Readout {
    app.importPDFViaMenu()
    return try readout(
      where: { (self.field($0, "pdfPagesImported") ?? 0) >= Double(n) && self.quiet($0) && (self.field($0, "pdfTextures") ?? 0) >= 1 && (self.field($0, "pdfPages") ?? 0) >= 1 },
      "\(n) pages are in and drawn", timeout: timeout)
  }

  func color(_ shot: Pixels, at p: CGPoint, scale s: Double) -> (Int, Int, Int) {
    let x = min(max(Int(Double(p.x) * s), 0), shot.width - 1), y = min(max(Int(Double(p.y) * s), 0), shot.height - 1)
    let i = (y * shot.width + x) * 4
    return (Int(shot.data[i]), Int(shot.data[i + 1]), Int(shot.data[i + 2]))
  }

  func assertColor(_ got: (Int, Int, Int), _ want: (Int, Int, Int), _ what: String, tolerance: Int = 45, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(
      abs(got.0 - want.0) <= tolerance && abs(got.1 - want.1) <= tolerance && abs(got.2 - want.2) <= tolerance,
      "\(what): \(got) is not \(want)", file: file, line: line)
  }

  /// A point of a PDF page (page units from its top-left) on the glass, given where the page's top-left is in the notebook.
  func onGlass(_ r: Readout, page origin: CGPoint, _ p: CGPoint) -> CGPoint { r.viewPoint(of: CGPoint(x: origin.x + p.x, y: origin.y + p.y)) }

  /// The first imported page of the sample PDF (Letter) after page 1 (Letter) of a notebook whose widest page is the A4 landscape one (842).
  static let firstImported = CGPoint(x: 115, y: 20 + 792 + 18)

  func stroke(_ points: [CGPoint], over duration: TimeInterval, settle: TimeInterval = 0.8) {
    var f = MultiTouch.Finger(start: points[0], lift: 0)
    let step = duration / Double(points.count - 1)
    for p in points.dropFirst() { f.move(to: p, over: step) }
    MultiTouch.perform([f], settle: settle)
  }

  func tap(_ p: CGPoint) {
    var f = MultiTouch.Finger(start: p, lift: 0)
    f.hold(until: 0.08)
    MultiTouch.perform([f], settle: 0.5)
  }

  // MARK: Import

  func testTheToolbarHasAPDFButtonAndTheImportPutsThePagesAfterThePageInView() throws {
    var r = try launch(pages: 3, extra: ["-RAVENINK_TEST_PDF", "3"])
    XCTAssertTrue(app.buttons["add-page-button"].exists, "the header has the new-page button (its menu has PDF)")
    XCTAssertEqual(r.pages, 3)
    // The page in the middle of the view (three Letter pages, 18 apart, from 20): the first on an iPad at the fit, the second on an iPhone
    // (the whole notebook is in view there).
    let middle = min(max(Int(((Double(r.centre.y) - 20 + 9) / (792 + 18)).rounded(.down)), 0), 2)
    r = try importPDF(pages: 3)
    XCTAssertEqual(r.pages, 6, "three pages went in, after the page in the middle of the view")
    XCTAssertEqual(field(r, "pdfTotal"), 3)
    XCTAssertEqual(field(r, "pdfImported"), 1)
    XCTAssertEqual(field(r, "pdfImportFailures"), 0)
    XCTAssertEqual(r.undo, 1, "one undo step for the whole file")
    XCTAssertEqual(r.assetFiles, 1, "the PDF is stored once")
    XCTAssertEqual(r.content.width, 842, accuracy: 0.5, "the notebook is as wide as its widest page: the A4 landscape one")
    // The view glided to the top of the first new page.
    let visibleHeight = r.viewport.height / r.zoom
    near(Double(r.centre.y) - visibleHeight / 2, 20 + Double(middle + 1) * (792 + 18) - 20, 1.5, "the first imported page's top is at the top of the screen")
    // 3 ordinary pages, then Letter (792), A4 landscape (595), Letter turned (612) in, and two more ordinary ones: the content's height.
    let heights: Double = 792 + 792 + 595 + 612 + 792 + 792
    near(r.content.height, 20 + heights + 5 * 18 + 20, 1, "the pages stack at their own sizes")
  }

  func testTheImportedPagesAreDrawnAndEachIsCentredAtItsOwnSizeAndTurned() throws {
    var r = try launch(pages: 1, extra: ["-RAVENINK_TEST_PDF", "3"])
    r = try importPDF(pages: 3)
    try waitForStillScreen()
    var shot = try screenshot()
    var s = Double(shot.width) / Double(r.viewport.width)
    let o = Self.firstImported
    assertColor(color(shot, at: onGlass(r, page: o, CGPoint(x: 150, y: 400)), scale: s), Self.red, "page 1 of the PDF: left half red")
    assertColor(color(shot, at: onGlass(r, page: o, CGPoint(x: 460, y: 400)), scale: s), Self.blue, "right half blue")
    // (The green square at the page's top-left is under the app's toolbar when the page is at the top of the screen: the render tests read it.)
    // Page 2 is the A4 landscape page (842 wide: the widest, flush with the notebook's edges), page 3 the turned one (red on top, 25 in from the edge).
    let second = CGPoint(x: 0, y: o.y + 792 + 18)
    let third = CGPoint(x: 25, y: second.y + 595 + 18)
    // Scroll down to them.
    slowDrag(from: CGPoint(x: r.viewport.width / 2, y: r.viewport.height * 0.8), to: CGPoint(x: r.viewport.width / 2, y: r.viewport.height * 0.8 - CGFloat((792 + 18) * r.zoom)), duration: 0.8, settle: 1.0)
    r = try readout(where: { self.quiet($0) && (self.field($0, "pdfPages") ?? 0) >= 1 }, "scrolled, drawn", timeout: 20)
    try waitForStillScreen()
    shot = try screenshot()
    s = Double(shot.width) / Double(r.viewport.width)
    let screen = CGRect(origin: .zero, size: r.viewport).insetBy(dx: 10, dy: 140)
    var probed = 0
    for (page, spot, want, what) in [
      (second, CGPoint(x: 150, y: 300), Self.red, "A4 landscape: red left"), (second, CGPoint(x: 700, y: 300), Self.blue, "A4 landscape: blue right"),
      (third, CGPoint(x: 400, y: 100), Self.red, "turned: red on top"), (third, CGPoint(x: 400, y: 500), Self.blue, "turned: blue below"),
    ] {
      let p = onGlass(r, page: page, spot)
      guard screen.contains(p) else { continue }
      assertColor(color(shot, at: p, scale: s), want, what)
      probed += 1
    }
    XCTAssertGreaterThanOrEqual(probed, 2, "the A4 landscape page is on screen after the scroll")
  }

  func testUndoTakesTheWholeImportOutAndRedoPutsItBack() throws {
    var r = try launch(pages: 2, extra: ["-RAVENINK_TEST_PDF", "3"])
    r = try importPDF(pages: 3)
    XCTAssertEqual(r.pages, 5)
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.pages == 2 && $0.undo == 0 && $0.redo == 1 && self.field($0, "pdfTotal") == 0 }, "the import is undone")
    XCTAssertEqual(r.assetFiles, 1, "the PDF's file stays in the notebook (nothing is collected yet)")
    app.buttons["redo-button"].tap()
    r = try readout(where: { $0.pages == 5 && self.field($0, "pdfTotal") == 3 }, "and redone")
  }

  func testAPasswordProtectedPDFIsRefusedWithAMessageAndNothingChanges() throws {
    var r = try launch(pages: 2, extra: ["-RAVENINK_TEST_PDF", "encrypted"])
    app.importPDFViaMenu()
    let alert = app.alerts.firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: 15), "a message says what is wrong")
    XCTAssertTrue(alert.staticTexts.allElementsBoundByIndex.contains { $0.label.lowercased().contains("password") }, "and why: \(alert.debugDescription)")
    alert.buttons.firstMatch.tap()
    r = try readout(where: { self.field($0, "pdfImportFailures") == 1 }, "the failure is counted")
    XCTAssertEqual(r.pages, 2, "no page was added")
    XCTAssertEqual(r.undo, 0, "and no undo step")
    XCTAssertEqual(field(r, "pdfTotal"), 0)
    XCTAssertEqual(r.assetFiles, 0, "nothing was stored")
  }

  func testBytesThatAreNoPDFAreRefusedToo() throws {
    var r = try launch(pages: 2, extra: ["-RAVENINK_TEST_PDF", "broken"])
    app.importPDFViaMenu()
    XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 15))
    app.alerts.firstMatch.buttons.firstMatch.tap()
    r = try readout(where: { self.field($0, "pdfImportFailures") == 1 }, "counted")
    XCTAssertEqual(r.pages, 2)
  }

  // MARK: Behaving as a page

  func testInkAndTheEraserAndTheLassoWorkOnAPDFPageAndThePDFIsNeverErased() throws {
    var r = try launch(pages: 1, extra: Self.pen + ["-RAVENINK_TEST_PDF", "1", "-RAVENINK_ERASER", "size=60,mode=stroke"])
    r = try importPDF(pages: 1)
    let o = CGPoint(x: 0, y: 20 + 792 + 18)   // a single Letter page: the notebook is 612 wide
    let from = onGlass(r, page: o, CGPoint(x: 60, y: 300)), to = onGlass(r, page: o, CGPoint(x: 260, y: 300))
    let before = r.strokes
    stroke([from, CGPoint(x: (from.x + to.x) / 2, y: from.y + 6), to], over: 0.7)
    r = try readout(where: { $0.strokes == before + 1 }, "a stroke on the PDF page")
    try waitForStillScreen()
    var shot = try screenshot()
    let s = Double(shot.width) / Double(r.viewport.width)
    let mid = CGPoint(x: (from.x + to.x) / 2, y: from.y + 6)
    assertColor(color(shot, at: mid, scale: s), (255, 255, 255), "white ink over the red PDF", tolerance: 50)

    // The lasso takes the ink and only the ink.
    app.buttons["lasso-button"].tap()
    // The loop in page units (20...300 across, 220...380 down): it must start on the page; on an iPhone at the fit 30 points left of the
    // stroke is already off the page's edge, and a loop begun off a page draws nothing.
    let loop = [CGPoint(x: 20, y: 220), CGPoint(x: 300, y: 220), CGPoint(x: 300, y: 380), CGPoint(x: 20, y: 380), CGPoint(x: 20, y: 220)].map { onGlass(r, page: o, $0) }
    stroke(loop, over: 1.6)
    r = try readout(where: { $0.selected >= 1 }, "the ink is selected")
    XCTAssertEqual(r.pages, 2, "no page came or went")
    tap(CGPoint(x: r.viewport.width * 0.9, y: r.viewport.height * 0.9))   // deselect, on the page

    // The eraser removes the stroke; the PDF under it is as it was.
    app.buttons["eraser-button"].tap()
    stroke([CGPoint(x: mid.x, y: mid.y - 50), CGPoint(x: mid.x, y: mid.y + 50)], over: 0.4)
    r = try readout(where: { $0.strokes == before }, "the stroke is erased")
    try waitForStillScreen()
    shot = try screenshot()
    assertColor(color(shot, at: mid, scale: s), Self.red, "the PDF is back under where the ink was: erasing never touches it")
    assertColor(color(shot, at: onGlass(r, page: o, CGPoint(x: 460, y: 300)), scale: s), Self.blue, "and the rest of the page is as it was")
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.strokes == before + 1 }, "undo gives the ink back")
  }

  func testUndoingTheImportWithASelectionOnItsPageLeavesNoSelectionBehind() throws {
    var r = try launch(pages: 1, extra: Self.pen + ["-RAVENINK_TEST_PDF", "1"])
    r = try importPDF(pages: 1)
    let o = CGPoint(x: 0, y: 20 + 792 + 18)
    let from = onGlass(r, page: o, CGPoint(x: 60, y: 300)), to = onGlass(r, page: o, CGPoint(x: 260, y: 300))
    stroke([from, CGPoint(x: (from.x + to.x) / 2, y: from.y + 6), to], over: 0.7)
    r = try readout(where: { $0.strokes == 1 }, "a stroke on the PDF page")
    app.buttons["lasso-button"].tap()
    let loop = [CGPoint(x: 20, y: 220), CGPoint(x: 300, y: 220), CGPoint(x: 300, y: 380), CGPoint(x: 20, y: 380), CGPoint(x: 20, y: 220)].map { onGlass(r, page: o, $0) }
    stroke(loop, over: 1.6)
    r = try readout(where: { $0.selected >= 1 }, "the ink is selected")
    // Undo twice with the selection up: the stroke, then the import (its page goes).
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.strokes == 0 }, "the stroke is undone")
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.pages == 1 && self.field($0, "pdfTotal") == 0 }, "the import is undone")
    XCTAssertEqual(r.selected, 0, "nothing is selected on a page that is gone")
    XCTAssertNil(r.selViewBox, "and no selection box is drawn")
    XCTAssertEqual(text(r, "menu"), "0", "nor its menu shown")
    // Redo puts the page back; nothing selected appears with it, and the pen still draws.
    app.buttons["redo-button"].tap()
    r = try readout(where: { $0.pages == 2 }, "redone")
    XCTAssertEqual(r.selected, 0)
  }

  func testPullingPastTheEndAfterAPDFPageAddsALetterPageOfTheNewPageTemplate() throws {
    var r = try launch(pages: 1, extra: ["-RAVENINK_TEST_PDF", "2"])
    r = try importPDF(pages: 2)   // [page, Letter, A4 landscape]
    XCTAssertEqual(r.pages, 3)
    near(r.content.height, 20 + 792 + 792 + 595 + 2 * 18 + 20, 1, "before")
    // To the end of the notebook, then a long pull.
    let x = r.viewport.width / 2
    // Only as many drags as it takes: a drag that starts at the end is itself a pull, and its rest adds a page (on an iPad the three pages are
    // barely taller than the screen at the fit, so four drags added four pages).
    for _ in 0..<4 {
      let bottom = Double(r.centre.y) + Double(r.viewport.height) / r.zoom / 2
      if bottom >= Double(r.content.height) - 1 { break }
      slowDrag(from: CGPoint(x: x, y: r.viewport.height * 0.8), to: CGPoint(x: x, y: r.viewport.height * 0.15), duration: 0.5, settle: 0.7)
      r = try atRest("dragged down")
    }
    r = try atRest("at the end")
    XCTAssertEqual(r.pages, 3, "getting to the end added no page")
    var f = MultiTouch.Finger(start: CGPoint(x: x, y: r.viewport.height * 0.8), lift: 0)
    f.move(to: CGPoint(x: x, y: r.viewport.height * 0.8 - 320), over: 0.8)
    f.hold(until: 1.3)
    MultiTouch.perform([f], settle: 0.5)
    r = try readout(where: { $0.pages == 4 && $0.phase == "idle" }, "a fourth page is added and the view settles", timeout: 12)
    near(r.content.height, 20 + 792 + 792 + 595 + 792 + 3 * 18 + 20, 1, "the new page is Letter (792 high), not the A4 landscape page's 595")
    XCTAssertEqual(r.content.width, 842, accuracy: 0.5)
    XCTAssertEqual(field(r, "pdfTotal"), 2, "the new page is not a page of the PDF")
    // The readout's "template" is the page in the middle of the view: at an iPad's fit that is still the A4 PDF page (no template), not the
    // new page at the bottom. Only when the middle is on the new page does it say the new page's template.
    let bottomOfPDF = 20 + 792 + 18 + 792 + 18 + 595 + 9.0
    if Double(r.centre.y) > bottomOfPDF {
      XCTAssertEqual(text(r, "template"), text(r, "newtemplate"), "it has the template pages added next get")
    } else {
      XCTAssertEqual(text(r, "template"), "custom", "the middle of the view is on the PDF page (no template)")
    }
  }

  func testAPinchIntoAPDFPageIsSharpAtTheTopAndNothingIsBlank() throws {
    var r = try launch(pages: 1, extra: ["-RAVENINK_TEST_PDF", "1"])
    r = try importPDF(pages: 1)
    let atFit = r.zoom
    // Into the PDF page's middle (page 2 of the notebook), wherever it is on the screen (an iPhone at the fit shows both pages, and the middle
    // of the screen is on page 1).
    let middleOfPDF = onGlass(r, page: CGPoint(x: 0, y: 20 + 792 + 18), CGPoint(x: 306, y: 396))
    let at = CGPoint(x: middleOfPDF.x, y: min(max(middleOfPDF.y, r.origin.y + r.viewport.height * 0.3), r.origin.y + r.viewport.height * 0.8))
    MultiTouch.pinch(at: at, from: 60, to: 300, duration: 0.9, settle: 1.6)
    r = try readout(where: { self.quiet($0) && $0.zoom > atFit * 3 && (self.field($0, "pdfTiles") ?? 0) >= 1 }, "zoomed in and the tiles have landed", timeout: 40)
    assertSmooth(r, "pinch into a PDF page")
    XCTAssertLessThanOrEqual(field(r, "pdfBytes") ?? 0, 160 * 1024 * 1024, "within the PDF cache's budget")
    try waitForStillScreen()
    let shot = try screenshot()
    let s = Double(shot.width) / Double(r.viewport.width)
    // The red/blue boundary is a vertical line through the page's middle: crisp (a pixel or two wide) at this zoom, whatever the page was
    // rasterised at before.
    // The pinch kept the page point under its fingers (led in 24 points down): the boundary is under the pinch's x, on the row it ended on.
    let y = Int(Double(at.y + 24) * s)
    let mid = Int(Double(at.x) * s)
    var transitional = 0, reds = 0, blues = 0
    for x in (mid - 160)..<(mid + 160) {
      let i = (y * shot.width + x) * 4
      let c = (Int(shot.data[i]), Int(shot.data[i + 1]), Int(shot.data[i + 2]))
      if c.0 > 150 && c.2 < 100 { reds += 1 } else if c.2 > 150 && c.0 < 100 { blues += 1 } else { transitional += 1 }
    }
    XCTAssertGreaterThan(reds, 40, "red on the left of the middle")
    XCTAssertGreaterThan(blues, 40, "blue on its right")
    XCTAssertLessThanOrEqual(transitional, 6, "the boundary is \(transitional) device pixels wide: sharp (an upscaled whole-page raster would be 20 or more)")
  }

  // MARK: A PDF page with what steps 5 and 6 added (two-finger undo, a picture over the PDF, paste)

  /// A notebook of 3 plain pages with one PDF page imported after the first, scrolled so the middle of the PDF page is the middle of the screen
  /// (an iPhone shows the page at the top of the screen otherwise, and what lands "in the middle of the view" lands on the next page).
  func openPDFPageAtTheMiddle(extra: [String]) throws -> Readout {
    let r0 = try launch(pages: 3, extra: extra + ["-RAVENINK_TEST_PDF", "1"])
    // The PDF goes after the page in the middle of the view: the first on an iPad, the second on an iPhone (it shows more of the notebook).
    let current = min(max(Int((Double(r0.centre.y) - 20) / 810), 0), 2)
    let r = try importPDF(pages: 1)
    return try align(CGPoint(x: 306, y: Double(current + 1) * 810 + 396), to: r.screenCentre)
  }

  func twoFingerTaps(at centre: CGPoint, times: [TimeInterval]) {
    var fingers: [MultiTouch.Finger] = []
    for t in times {
      for dx in [CGFloat(-30), 30] {
        var f = MultiTouch.Finger(start: CGPoint(x: centre.x + dx, y: centre.y), lift: 0, down: t)
        f.hold(until: t + 0.08)
        fingers.append(f)
      }
    }
    MultiTouch.perform(fingers, settle: 0.6)
  }

  func quadrants(_ n: Int) -> [(Int, Int, Int)] {
    let palette = [(230, 40, 40), (40, 200, 70), (50, 90, 235), (240, 210, 40)]
    return (0..<4).map { palette[(n + $0) % 4] }
  }

  func at(_ box: CGRect, _ fx: CGFloat, _ fy: CGFloat) -> CGPoint { CGPoint(x: box.minX + fx * box.width, y: box.minY + fy * box.height) }

  /// Two fingers tapping twice undoes, on a PDF page as on any page: the stroke drawn on it goes, the PDF stays; again, and the import goes.
  func testTwoFingersTappingTwiceUndoesOnAPDFPage() throws {
    var r = try openPDFPageAtTheMiddle(extra: Self.pen)
    let c = r.screenCentre
    let strokes = r.strokes
    stroke([CGPoint(x: c.x - 60, y: c.y), CGPoint(x: c.x, y: c.y + 10), CGPoint(x: c.x + 60, y: c.y)], over: 0.6)
    r = try readout(where: { $0.strokes == strokes + 1 && $0.undo == 2 }, "a stroke on the PDF page")
    let spot = CGPoint(x: c.x, y: c.y + 80)
    twoFingerTaps(at: spot, times: [0])
    r = try atRest("one two-finger tap")
    XCTAssertEqual(r.undo, 2, "one tap does nothing")
    twoFingerTaps(at: spot, times: [0, 0.25])
    r = try readout(where: { $0.undo == 1 }, "two two-finger taps undid the stroke")
    XCTAssertEqual(r.strokes, strokes)
    XCTAssertEqual(r.pages, 4, "the PDF page is still there")
    XCTAssertEqual(field(r, "pdfTotal"), 1)
    twoFingerTaps(at: spot, times: [0, 0.25])
    r = try readout(where: { $0.undo == 0 }, "two more undid the import")
    XCTAssertEqual(r.pages, 3)
    XCTAssertEqual(field(r, "pdfTotal"), 0)
  }

  /// A picture placed on a PDF page is over the PDF and one touch on it with the lasso selects and moves it; ink over both stays over.
  func testAPictureOnAPDFPageIsOverItAndALassoTouchSelectsAndMovesItInOneGesture() throws {
    var r = try openPDFPageAtTheMiddle(extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso", "-RAVENINK_TEST_IMAGE", "1200x800"])
    app.buttons["image-button"].tap()
    r = try readout(where: { $0.imported >= 1 && $0.selImages >= 1 && !$0.selLifted && $0.imgPending == 0 && $0.imgPlaceholders == 0 && $0.images >= 1 }, "the picture is in and drawn", timeout: 25)
    var box = try XCTUnwrap(r.selViewBox)
    try waitForStillScreen()
    var shot = try screenshot()
    let s = Double(shot.width) / Double(r.viewport.width)
    let q = quadrants(1)
    assertColor(color(shot, at: at(box, 0.40, 0.40), scale: s), q[0], "the picture's top-left quadrant, over the PDF")
    assertColor(color(shot, at: at(box, 0.40, 0.65), scale: s), q[2], "its bottom-left quadrant, over the PDF")
    // The PDF is where the picture is not: the red left half of the page.
    let pdfSpot = CGPoint(x: box.minX - 6, y: box.midY)
    if pdfSpot.x > 4 { assertColor(color(shot, at: pdfSpot, scale: s), Self.red, "the PDF beside the picture") }
    // Deselect with a tap on the page below the picture, then touch the picture and drag: one gesture selects and moves.
    tap(CGPoint(x: r.screenCentre.x, y: box.maxY + 36))
    r = try readout(where: { $0.selected == 0 }, "cleared")
    let undos = r.undo
    var f = MultiTouch.Finger(start: CGPoint(x: box.midX, y: box.midY), lift: 0)
    f.move(to: CGPoint(x: box.midX + 40, y: box.midY - 30), over: 0.6)
    f.hold(until: 1.0)
    MultiTouch.perform([f], settle: 1.0)
    r = try readout(where: { $0.drops == 1 && !$0.selLifted && $0.selImages == 1 }, "selected and moved by one gesture")
    let moved = try XCTUnwrap(r.selViewBox)
    XCTAssertEqual(Double(moved.minX - box.minX), 40, accuracy: 6)
    XCTAssertEqual(Double(moved.minY - box.minY), -30, accuracy: 6)
    XCTAssertEqual(r.undo, undos + 1, "one undo step for the move")
    XCTAssertEqual(field(r, "pdfTotal"), 1, "the PDF page did not move or change")
    box = moved
  }

  /// Step 6's picture controls on a picture over a PDF page: the hold brings the picture's menu (Share and Crop, no Take Screenshot), a crop is
  /// one undo step and leaves the PDF as it was, and the X removes the picture (the PDF page stays).
  func testOnAPDFPageAPicturesHoldMenuCropAndXWork() throws {
    var r = try openPDFPageAtTheMiddle(extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso", "-RAVENINK_TEST_IMAGE", "1200x800"])
    app.buttons["image-button"].tap()
    r = try readout(where: { $0.imported >= 1 && $0.selImages >= 1 && !$0.selLifted && $0.imgPending == 0 && $0.imgPlaceholders == 0 && $0.images >= 1 }, "the picture is in and drawn", timeout: 25)
    let box = try XCTUnwrap(r.selViewBox)
    tap(CGPoint(x: r.screenCentre.x, y: box.maxY + 36))
    r = try readout(where: { $0.selected == 0 }, "cleared")
    // The hold: selected, its menu up.
    var hold = MultiTouch.Finger(start: CGPoint(x: box.midX, y: box.midY), lift: 0)
    hold.hold(until: 0.9)
    MultiTouch.perform([hold], settle: 0.7)
    r = try readout(where: { $0.selImages == 1 && $0.menuUp }, "the hold selected the picture and brought its menu")
    let undo = r.undo
    tapMenuEntry("Crop")
    r = try readout(where: { $0.cropping }, "crop mode")
    var f = MultiTouch.Finger(start: CGPoint(x: box.minX, y: box.minY), lift: 0)
    f.move(to: CGPoint(x: box.minX + box.width * 0.3, y: box.minY + box.height * 0.3), over: 0.5)
    f.hold(until: 0.8)
    MultiTouch.perform([f], settle: 0.6)
    r = try readout(where: { ($0.crop?[0] ?? 0) > 0.2 }, "the window follows the finger")
    app.buttons["ink-crop-done"].tap()
    r = try readout(where: { !$0.cropping && $0.selImages == 1 }, "cropped")
    XCTAssertEqual(r.undo, undo + 1, "one undo step")
    XCTAssertEqual(field(r, "pdfTotal"), 1, "the PDF page is unchanged")
    let x = app.buttons["ink-picture-remove"]
    XCTAssertTrue(x.waitForExistence(timeout: 3))
    x.tap()
    r = try readout(where: { $0.imagesTotal == 0 && $0.selected == 0 }, "the X removed the picture")
    XCTAssertEqual(r.undo, undo + 2)
    XCTAssertEqual(field(r, "pdfTotal"), 1, "and only the picture")
  }

  /// A picture on the pasteboard is pasted onto a PDF page where it is held, over the PDF.
  func testAPictureOnThePasteboardIsPastedOntoAPDFPage() throws {
    let picture = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400), format: {
      let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f
    }()).image { c in
      UIColor(red: 0.9, green: 0.85, blue: 0.1, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
      UIColor(red: 0.15, green: 0.8, blue: 0.3, alpha: 1).setFill(); c.fill(CGRect(x: 300, y: 0, width: 300, height: 400))
    }
    defer { UIPasteboard.general.items = [] }
    UIPasteboard.general.setData(picture.pngData()!, forPasteboardType: "public.png")
    var r = try openPDFPageAtTheMiddle(extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso"])
    let spot = CGPoint(x: r.screenCentre.x, y: r.screenCentre.y - 30)
    var f = MultiTouch.Finger(start: spot, lift: 0)
    f.hold(until: 1.2)
    MultiTouch.perform([f], settle: 0.6)
    r = try readout(where: { $0.pasteOffered && $0.menuUp }, "paste is offered on the PDF page")
    tapMenuEntry("Paste")
    let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
    if allow.waitForExistence(timeout: 3) { allow.tap() }
    r = try readout(where: { $0.imported >= 1 && $0.selImages == 1 && $0.imgPending == 0 && $0.imgPlaceholders == 0 }, "the picture is pasted", timeout: 20)
    let box = try XCTUnwrap(r.selViewBox)
    XCTAssertEqual(Double(box.midX), Double(spot.x), accuracy: 30, "centred on the hold")
    try waitForStillScreen()
    let shot = try screenshot(), s = Double(shot.width) / Double(r.viewport.width)
    assertColor(color(shot, at: at(box, 0.25, 0.5), scale: s), (230, 217, 26), "its left half, over the PDF")
    assertColor(color(shot, at: at(box, 0.75, 0.5), scale: s), (38, 204, 77), "its right half, over the PDF")
    XCTAssertEqual(field(r, "pdfTotal"), 1)
  }

  // MARK: A long PDF, and a relaunch

  func testAFiftyPagePDFOpensAndFlingingThroughItKeepsTheCacheInItsBudget() throws {
    var r = try launch(pages: 1, extra: ["-RAVENINK_TEST_PDF", "50"])
    let started = Date()
    r = try importPDF(pages: 50, timeout: 60)
    let first = Date().timeIntervalSince(started)
    XCTAssertLessThan(first, 30, "the first page is drawn (the plan's budget is 0.5 s on the iPad; a simulator under load is allowed far more)")
    XCTAssertEqual(r.pages, 51)
    XCTAssertEqual(field(r, "pdfTotal"), 50)
    XCTAssertEqual(r.assetFiles, 1, "one file, fifty pages")
    // Fling down through the pages.
    for _ in 0..<5 {
      var f = MultiTouch.Finger(start: CGPoint(x: r.viewport.width / 2, y: r.origin.y + r.viewport.height * 0.85), lift: 0)
      f.move(to: CGPoint(x: r.viewport.width / 2, y: r.origin.y + r.viewport.height * 0.15), over: 0.12)
      MultiTouch.perform([f], settle: 1.2)
    }
    r = try readout(where: { self.quiet($0) && (self.field($0, "pdfPages") ?? 0) >= 1 }, "settled on a page, drawn", timeout: 40)
    XCTAssertLessThanOrEqual(field(r, "pdfBytes") ?? 0, 160 * 1024 * 1024, r.raw)
    XCTAssertLessThanOrEqual(field(r, "pdfPeakBytes") ?? 0, 160 * 1024 * 1024, "never over the budget at any moment (the peak since launch)")
    XCTAssertEqual(field(r, "pdfFailures"), 0)
    try waitForStillScreen()
    let shot = try screenshot()
    var coloured = 0
    for y in stride(from: 150, to: shot.height, by: 6) {
      for x in stride(from: 0, to: shot.width, by: 6) {
        let i = (y * shot.width + x) * 4
        let c = (Int(shot.data[i]), Int(shot.data[i + 1]), Int(shot.data[i + 2]))
        if (c.0 > 150 && c.2 < 100) || (c.2 > 150 && c.0 < 100) { coloured += 1 }
      }
    }
    XCTAssertGreaterThan(coloured, 500, "the page in view is drawn: red and blue halves are on the glass")
  }

  /// A steady scroll (a drag at a constant speed, then the next, no fling) through a long PDF: the cache holds its budget at every moment (the
  /// peak since launch, not only what the last frame left), no frame shows a PDF page white (a page in view with no raster at all), and the
  /// rasters made are about one whole page for each page that came into view (plus the look-ahead), not a raster per frame.
  func testASteadyScrollThroughAPDFNeverGoesOverTheBudgetShowsNoWhitePageAndRastersOnlyWhatIsNeeded() throws {
    var r = try launch(pages: 1, extra: ["-RAVENINK_TEST_PDF", "50"])
    r = try importPDF(pages: 50, timeout: 60)
    r = try readout(where: { self.quiet($0) }, "quiet", timeout: 30)
    let white0 = field(r, "pdfWhite") ?? 0, rasters0 = field(r, "pdfRasters") ?? 0, evictions0 = field(r, "pdfEvictions") ?? 0
    let y0 = Double(r.centre.y)
    let x = r.viewport.width / 2
    for _ in 0..<12 {
      slowDrag(from: CGPoint(x: x, y: r.viewport.height * 0.85), to: CGPoint(x: x, y: r.viewport.height * 0.2), duration: 1.6, rest: 0.05, settle: 0.1)
    }
    r = try readout(where: { self.quiet($0) }, "settled", timeout: 40)
    let scrolled = Double(r.centre.y) - y0
    let pitch = 792.0 + 18
    let pagesPassed = max(scrolled / pitch, 1)
    let white = (field(r, "pdfWhite") ?? 0) - white0, rasters = (field(r, "pdfRasters") ?? 0) - rasters0, evictions = (field(r, "pdfEvictions") ?? 0) - evictions0
    let peak = field(r, "pdfPeakBytes") ?? 0
    print("[pdf scroll] \(r.viewport.width)x\(r.viewport.height): scrolled \(Int(scrolled)) units = \(String(format: "%.1f", pagesPassed)) pages; white frames \(Int(white)); rasters \(Int(rasters)); evictions \(Int(evictions)); peak \(String(format: "%.1f", peak / 1_048_576)) MB; now \(String(format: "%.1f", (field(r, "pdfBytes") ?? 0) / 1_048_576)) MB; textures \(Int(field(r, "pdfTextures") ?? 0)); pages in view \(Int(field(r, "pdfPages") ?? 0)); tiles \(Int(field(r, "pdfTiles") ?? 0)); zoom \(r.zoom)")
    XCTAssertGreaterThan(pagesPassed, 8, "the scroll went through many pages")
    XCTAssertLessThanOrEqual(peak, 160 * 1024 * 1024, "the cache never held more than its budget, at any moment")
    XCTAssertEqual(white, 0, "no frame showed a PDF page white while scrolling")
    XCTAssertLessThanOrEqual(rasters, pagesPassed * 1.5 + 10, "about one raster for each page that came in (plus the look-ahead), not one for each frame")
    XCTAssertEqual(field(r, "pdfFailures"), 0)
  }

  func testTheImportedPagesAndTheInkOnThemSurviveARelaunch() throws {
    let name = "pdf-\(UUID().uuidString.prefix(8))"
    let notebook = ["-RAVENINK_NOTEBOOK", name]
    var r = try launch(pages: 1, extra: Self.pen + notebook + ["-RAVENINK_FRESH", "1", "-RAVENINK_TEST_PDF", "3"])
    r = try importPDF(pages: 3)
    let o = CGPoint(x: 115, y: 20 + 792 + 18)
    let from = onGlass(r, page: o, CGPoint(x: 60, y: 300)), to = onGlass(r, page: o, CGPoint(x: 260, y: 300))
    let before = r.strokes
    stroke([from, CGPoint(x: (from.x + to.x) / 2, y: from.y + 5), to], over: 0.7)
    r = try readout(where: { $0.strokes == before + 1 && $0.raw.contains("unsaved=0") && $0.saves >= 1 }, "saved", timeout: 15)
    app.terminate()

    // Relaunched without the PDF flag: nothing is imported again; the pages come from the notebook, their rasters from the stored file.
    r = try launch(pages: 1, extra: Self.pen + notebook)
    XCTAssertEqual(r.pages, 4, "the pages are back")
    XCTAssertEqual(field(r, "pdfTotal"), 3)
    XCTAssertEqual(r.assetFiles, 1)
    XCTAssertEqual(r.content.width, 842, accuracy: 0.5)
    slowDrag(from: CGPoint(x: r.viewport.width / 2, y: r.viewport.height * 0.85), to: CGPoint(x: r.viewport.width / 2, y: r.viewport.height * 0.85 - CGFloat(792 * r.zoom) * 0.9), duration: 0.8, settle: 1.0)
    r = try readout(where: { self.quiet($0) && (self.field($0, "pdfTextures") ?? 0) >= 1 && (self.field($0, "pdfPages") ?? 0) >= 1 }, "the PDF is drawn again", timeout: 40)
    XCTAssertGreaterThanOrEqual(r.strokes, 1, "the ink on the PDF page is back")
    try waitForStillScreen()
    let shot = try screenshot()
    let s = Double(shot.width) / Double(r.viewport.width)
    assertColor(color(shot, at: onGlass(r, page: o, CGPoint(x: 460, y: 500)), scale: s), Self.blue, "the PDF page's right half, drawn again from the stored file")
  }
}
