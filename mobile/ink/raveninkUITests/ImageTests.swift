import XCTest
import UIKit
import ImageIO

/// Images on pages, driven by a finger. The photo picker cannot be driven, so the app is started with `-RAVENINK_TEST_IMAGE WxH`: the
/// toolbar's image button then inserts a generated picture through the same road a picked photo takes (import, store, place, select).
/// The generated picture's quadrants are red, green, blue and yellow, rotated by the number of the insert, a white frame round it and a
/// black dot in its top-left quadrant, so a move, a resize or a turn can be read off the glass.
///
/// What these prove is the app's side: where a picture lands and how big, that it follows a finger (looked at while the finger rests
/// between moves: an XCUITest screenshot arrives up to half a second late, so a frame-exact claim is in the engine's render tests, which
/// read every frame back), resizing about a corner with the aspect kept, undo and redo of each, ink over a picture and under
/// it after the picture moved, the eraser leaving pictures alone, the lasso's actions, a relaunch, and memory with twenty large pictures.
final class ImageTests: InkTestCase {
  static let flags = ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso", "-RAVENINK_TEST_IMAGE", "1200x800"]
  static let penFlags = ["-RAVENINK_PEN", "thickness=6,sensitivity=0,sharpness=0,color=FFFFFF"]

  override func setUp() {
    super.setUp()
    panWithTwoFingers = true
  }

  // MARK: Helpers

  /// The generated picture of insert `n` (1, 2, ...): its quadrant colours, top-left first (the palette rotated by `n`).
  func quadrants(_ n: Int) -> [(Int, Int, Int)] {
    let palette = [(230, 40, 40), (40, 200, 70), (50, 90, 235), (240, 210, 40)]
    return (0..<4).map { palette[(n + $0) % 4] }
  }

  @discardableResult
  func insert(_ n: Int = 1) throws -> Readout {
    app.buttons["image-button"].tap()
    return try readout(
      where: { $0.imported >= n && $0.selImages >= 1 && !$0.selLifted && $0.imgPending == 0 && $0.imgPlaceholders == 0 && $0.images >= 1 },
      "picture \(n) is in, selected and drawn", timeout: 25)
  }

  func currentReadout() -> Readout? { Readout(app.staticTexts["ink-readout"].label) }

  func path(_ points: [CGPoint], over duration: TimeInterval, hold: TimeInterval = 0) -> MultiTouch.Finger {
    var f = MultiTouch.Finger(start: points[0], lift: 0)
    let step = duration / Double(max(points.count - 1, 1))
    for p in points.dropFirst() { f.move(to: p, over: step) }
    if hold > 0 { f.hold(until: duration + hold) }
    return f
  }

  func tap(_ p: CGPoint) {
    var f = MultiTouch.Finger(start: p, lift: 0)
    f.hold(until: 0.08)
    MultiTouch.perform([f], settle: 0.5)
  }

  /// A finger held on the page: on empty paper, with something on the clipboard, that offers "paste" (as ravenh does; a tap does not).
  func hold(_ p: CGPoint, for seconds: TimeInterval = 1.2) {
    var f = MultiTouch.Finger(start: p, lift: 0)
    f.hold(until: seconds)
    MultiTouch.perform([f], settle: 0.6)
  }

  /// A lasso loop round `rect` (view points), then waits for a selection: the lasso selects areas (a tap picks nothing).
  @discardableResult
  func loop(around rect: CGRect) throws -> Readout {
    let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    var points: [CGPoint] = []
    for i in 0..<4 {
      let a = corners[i], b = corners[(i + 1) % 4]
      for k in 0..<8 { let t = CGFloat(k) / 8; points.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
    }
    points.append(corners[0])
    MultiTouch.perform([path(points, over: 1.6)], settle: 0.8)
    return try readout(where: { $0.selected > 0 && !$0.selLifted && !$0.loopUp }, "the loop selected something")
  }

  /// A tap inside the selected picture brings the native options menu up.
  @discardableResult
  func openMenu(_ r: Readout) throws -> Readout {
    let b = try XCTUnwrap(r.selViewBox)
    tap(CGPoint(x: b.midX, y: b.midY))
    return try readout(where: { $0.menuUp && $0.selected > 0 }, "a tap inside the selection brought the menu up")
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

  /// The point at fractions (fx, fy) of a box (view points).
  func at(_ box: CGRect, _ fx: CGFloat, _ fy: CGFloat) -> CGPoint { CGPoint(x: box.minX + fx * box.width, y: box.minY + fy * box.height) }

  func scale(_ shot: Pixels, _ r: Readout) -> Double { Double(shot.width) / Double(r.viewport.width) }

  /// The share of the pixels of `area` (view points) that are in `b`, offset by (dx, dy) view points, the colour they are in `a`.
  func rigidShare(_ a: Pixels, _ b: Pixels, in area: CGRect, dx: Double, dy: Double, scale s: Double) -> Double {
    var same = 0, total = 0
    let ox = Int((dx * s).rounded()), oy = Int((dy * s).rounded())
    for y in stride(from: Int(area.minY * s), to: Int(area.maxY * s), by: 3) {
      for x in stride(from: Int(area.minX * s), to: Int(area.maxX * s), by: 3) {
        let bx = x + ox, by = y + oy
        guard x >= 0, y >= 0, x < a.width, y < a.height, bx >= 0, by >= 0, bx < b.width, by < b.height else { continue }
        let i = (y * a.width + x) * 4, j = (by * b.width + bx) * 4
        total += 1
        if abs(Int(a.data[i]) - Int(b.data[j])) <= 14, abs(Int(a.data[i + 1]) - Int(b.data[j + 1])) <= 14, abs(Int(a.data[i + 2]) - Int(b.data[j + 2])) <= 14 { same += 1 }
      }
    }
    return total > 0 ? Double(same) / Double(total) : 0
  }

  func startRun(extra: [String] = []) throws -> Readout { try launch(extra: Self.flags + extra) }

  // MARK: The image tool's photo strip (a generated library: `-RAVENINK_FAKE_PHOTOS`)

  func photosRun(_ mode: String) throws -> Readout {
    try launch(extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso", "-RAVENINK_FAKE_PHOTOS", mode])
  }

  func testTheImageToolShowsTheFiveNewestPhotosAtOnceAndATapInsertsOne() throws {
    var r = try photosRun("1")
    app.buttons["image-button"].tap()
    let first = app.buttons["recent-photo"].firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 5), "the strip is there")
    XCTAssertEqual(app.buttons.matching(identifier: "recent-photo").count, 5, "the five newest photos (prefetched when the notebook opened)")
    XCTAssertTrue(app.buttons["photo-gallery-button"].exists, "and the gallery entry")
    XCTAssertFalse(app.otherElements["photos-denied"].exists)
    first.tap()
    r = try readout(where: { $0.imported == 1 && $0.selImages == 1 && $0.imgPending == 0 && $0.imgPlaceholders == 0 }, "the photo was inserted, selected and drawn", timeout: 25)
    XCTAssertEqual(r.imagesTotal, 1)
    XCTAssertEqual(r.undo, 1)
    XCTAssertEqual(r.tool, "lasso")
  }

  func testTheFirstOpenAsksForAccessAndThenShowsThePhotos() throws {
    _ = try photosRun("ask")
    app.buttons["image-button"].tap()
    XCTAssertTrue(app.buttons["recent-photo"].firstMatch.waitForExistence(timeout: 5), "granted at the first open: the strip fills")
    XCTAssertEqual(app.buttons.matching(identifier: "recent-photo").count, 5)
  }

  func testDeniedAccessLeavesTheGalleryAndSaysWhy() throws {
    _ = try photosRun("denied")
    app.buttons["image-button"].tap()
    XCTAssertTrue(app.buttons["photo-gallery-button"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["photos-denied"].exists || app.otherElements["photos-denied"].exists, "a line says why there are no thumbnails")
    XCTAssertEqual(app.buttons.matching(identifier: "recent-photo").count, 0)
  }

  func testLimitedAccessShowsTheSelectionAndAChooseEntry() throws {
    _ = try photosRun("limited")
    app.buttons["image-button"].tap()
    XCTAssertTrue(app.buttons["recent-photo"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["photos-manage-limited"].exists)
  }

  // MARK: Pictures are under the ink

  /// The share of the pixels of `box` (view points) that read as ink: close to white or pink or blue-grey (the generated strokes), far from every
  /// colour of the generated picture and its frame.
  func inkShare(_ shot: Pixels, _ box: CGRect, scale s: Double) -> Double {
    var ink = 0, total = 0
    func isPicture(_ c: (Int, Int, Int)) -> Bool {
      let palette = [(230, 40, 40), (40, 200, 70), (50, 90, 235), (240, 210, 40)]
      return palette.contains { abs($0.0 - c.0) < 40 && abs($0.1 - c.1) < 40 && abs($0.2 - c.2) < 40 }
    }
    for y in stride(from: Int(box.minY * s), to: Int(box.maxY * s), by: 2) {
      for x in stride(from: Int(box.minX * s), to: Int(box.maxX * s), by: 2) {
        guard x >= 0, y >= 0, x < shot.width, y < shot.height else { continue }
        let i = (y * shot.width + x) * 4
        let c = (Int(shot.data[i]), Int(shot.data[i + 1]), Int(shot.data[i + 2]))
        total += 1
        // Over a quadrant, a pixel that is none of the four picture colours is ink (or antialiasing of it).
        if !isPicture(c) && !(c.0 > 235 && c.1 > 235 && c.2 > 235 && false) { ink += 1 }
      }
    }
    return total > 0 ? Double(ink) / Double(total) : 0
  }

  /// The owner's report on the iPad: pictures went above the writing. A picture belongs to the page and is UNDER all its ink: what was written
  /// before it is inserted stays visible over it, new ink too, and it stays so after the picture moves, resizes and comes back from an undo.
  func testExistingInkStaysOverANewlyInsertedPictureAndAfterItMovesAndAnUndo() throws {
    var r = try startRun(extra: ["-RAVENINK_STROKES", "300"])
    let page = try screenshot()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    // The picture's inner quadrants (inside its white frame): where the colours are and any ink would have to show.
    let inner = box.insetBy(dx: box.width * 0.12, dy: box.height * 0.18)
    try waitForStillScreen()
    var shot = try screenshot()
    let s = scale(shot, r)
    let share0 = inkShare(shot, inner, scale: s)
    XCTAssertGreaterThan(share0, 0.025, "the writing that was there before shows over the new picture (\(share0) of its pixels are ink)")
    XCTAssertEqual(inkShare(page, inner, scale: s) > 0.03, true, "(there was ink under it: the page before has it too)")
    // Move it by hand: the ink stays over it.
    var f = MultiTouch.Finger(start: CGPoint(x: box.midX, y: box.midY), lift: 0)
    f.move(to: CGPoint(x: box.midX + 60, y: box.midY + 40), over: 0.5)
    f.hold(until: 0.9)
    MultiTouch.perform([f], settle: 1.0)
    r = try readout(where: { $0.drops == 1 && !$0.selLifted }, "moved")
    try waitForStillScreen()
    shot = try screenshot()
    let moved = try XCTUnwrap(r.selViewBox).insetBy(dx: box.width * 0.12, dy: box.height * 0.18)
    XCTAssertGreaterThan(inkShare(shot, moved, scale: s), 0.025, "still over it after the move")
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.undo == 1 }, "the move undone")
    try waitForStillScreen()
    shot = try screenshot()
    XCTAssertGreaterThan(inkShare(shot, inner, scale: s), 0.025, "and after the undo")
  }

  // MARK: The lasso on a picture

  /// A point of empty paper below the picture, clear of the toolbar (a tap there clears the selection).
  func emptyPaperBelow(_ box: CGRect, _ r: Readout) -> CGPoint { CGPoint(x: r.origin.x + r.viewport.width / 2, y: min(box.maxY + 160, r.origin.y + r.viewport.height - 90)) }

  /// With the lasso in hand a touch that lands on a picture selects it and moves it in ONE gesture, no tap first: a finger with "pencil only" off,
  /// and (the same road for the Pencil, which the simulator has not) a finger with it on. One undo step.
  func testATouchDownOnAnUnselectedPictureAndADragSelectsAndMovesItInOneGesture() throws {
    var r = try startRun()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    tap(emptyPaperBelow(box, r))
    r = try readout(where: { $0.selected == 0 }, "cleared")
    XCTAssertEqual(r.undo, 1)
    var f = MultiTouch.Finger(start: CGPoint(x: box.midX, y: box.midY), lift: 0)
    f.move(to: CGPoint(x: box.midX + 70, y: box.midY - 50), over: 0.6)
    f.hold(until: 1.0)
    MultiTouch.perform([f], settle: 1.0)
    r = try readout(where: { $0.drops == 1 && !$0.selLifted && $0.selImages == 1 }, "selected and moved by one gesture")
    let moved = try XCTUnwrap(r.selViewBox)
    XCTAssertEqual(Double(moved.minX - box.minX), 70, accuracy: 6)
    XCTAssertEqual(Double(moved.minY - box.minY), -50, accuracy: 6)
    XCTAssertEqual(r.undo, 2, "the insert and ONE step for the move")
    // The same with "pencil only" on: a finger on a picture is the lasso's, elsewhere it pans.
    tap(emptyPaperBelow(moved, r))
    r = try readout(where: { $0.selected == 0 }, "cleared again")
    app.revealInToolRow(app.buttons["pencil-only-toggle"]).tap()
    r = try readout(where: { $0.raw.contains("pencilOnly=1") }, "pencil only is on")
    var g = MultiTouch.Finger(start: CGPoint(x: moved.midX, y: moved.midY), lift: 0)
    g.move(to: CGPoint(x: moved.midX - 40, y: moved.midY + 30), over: 0.5)
    g.hold(until: 0.9)
    MultiTouch.perform([g], settle: 1.0)
    r = try readout(where: { $0.drops == 2 && !$0.selLifted && $0.selImages == 1 }, "moved with pencil only on")
    XCTAssertEqual(Double(try XCTUnwrap(r.selViewBox).minX - moved.minX), -40, accuracy: 6)
    XCTAssertEqual(r.undo, 3)
  }

  func testATapOnAPictureSelectsItNoMenuAndTheNextTapBringsTheNativeMenu() throws {
    var r = try startRun()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    tap(emptyPaperBelow(box, r))
    r = try readout(where: { $0.selected == 0 }, "cleared")
    tap(CGPoint(x: box.midX, y: box.midY))
    r = try readout(where: { $0.selImages == 1 && !$0.selLifted }, "the tap selected the picture")
    XCTAssertFalse(r.menuUp, "selecting brings no menu")
    XCTAssertEqual(r.undo, 1, "a tap moves nothing")
    tap(CGPoint(x: box.midX, y: box.midY))
    r = try readout(where: { $0.menuUp }, "the second tap inside brings the menu")
    tapMenuEntry("Duplicate")
    r = try readout(where: { $0.imagesTotal == 2 }, "an action on the picture works")
  }

  func testALoopStartedOnEmptyPaperRoundAPictureSelectsItAndATouchOnItAfterwardsIsTheSelectionsOwn() throws {
    var r = try startRun()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    tap(emptyPaperBelow(box, r))
    r = try readout(where: { $0.selected == 0 }, "cleared")
    r = try loop(around: box.insetBy(dx: -30, dy: -30))
    XCTAssertEqual(r.selImages, 1, "a loop that starts on empty paper picks the picture")
  }

  // MARK: Inserting

  func testTheImageButtonPutsAPictureInTheMiddleOfTheViewSelectedAndDrawnInItsOwnColours() throws {
    var r = try startRun(extra: ["-RAVENINK_CALIBRATION", "1"])
    XCTAssertEqual(r.imagesTotal, 0)
    let empty = try screenshot()
    XCTAssertTrue(app.buttons["image-button"].exists, "the toolbar has an image button")
    r = try insert()
    XCTAssertEqual(r.imagesTotal, 1)
    XCTAssertEqual(r.selected, 1)
    XCTAssertEqual(r.undo, 1, "one undo step: image")
    XCTAssertEqual(r.assetFiles, 1)
    XCTAssertEqual(r.importFailures, 0)
    XCTAssertFalse(r.menuUp, "no menu comes up by itself (a tap inside the selection brings it)")
    XCTAssertEqual(r.tool, "lasso", "the lasso is in hand so the picture can be moved and resized at once")
    let box = try XCTUnwrap(r.selViewBox)
    XCTAssertEqual(Double(box.midX), r.screenCentre.x, accuracy: 12, "in the middle of the view")
    // At the middle of the view, moved the least that keeps it on the page under the middle (a phone's shorter view at the fit has the middle
    // near page 1's bottom edge).
    let centre = r.pagePoint(under: r.screenCentre).y, half = Double(box.height) / r.zoom / 2
    let page = max(0, ((centre - Self.pageTop) / (792 + 18)).rounded(.down)), top = Self.pageTop + page * (792 + 18)
    let expectedY = r.viewPoint(of: CGPoint(x: 0, y: min(max(centre, top + half), top + 792 - half))).y
    XCTAssertEqual(Double(box.midY), Double(expectedY), accuracy: 12)
    // 1200 x 800 pixels: 60 % of the page's width (367.2 units of a 612-unit Letter page) and its aspect.
    XCTAssertEqual(Double(box.width) / r.zoom, 367.2, accuracy: 2)
    XCTAssertEqual(Double(box.width / box.height), 1.5, accuracy: 0.02)
    let shot = try screenshot(), s = scale(shot, r)
    let q = quadrants(1)
    assertColor(color(shot, at: at(box, 0.40, 0.40), scale: s), q[0], "top-left quadrant")
    assertColor(color(shot, at: at(box, 0.60, 0.40), scale: s), q[1], "top-right quadrant")
    assertColor(color(shot, at: at(box, 0.40, 0.65), scale: s), q[2], "bottom-left quadrant")
    assertColor(color(shot, at: at(box, 0.60, 0.65), scale: s), q[3], "bottom-right quadrant")
    assertColor(color(shot, at: at(box, 0.25, 0.25), scale: s), (0, 0, 0), "the dot in the top-left quadrant", tolerance: 60)
    XCTAssertGreaterThan(differingPixels(empty, shot, belowRow: 120), 5000, "the page changed where the picture is")
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.imagesTotal == 0 && $0.undo == 0 }, "undone")
  }

  func testTwoInsertsAreTwoPicturesTheNewestOnTopOfTheOther() throws {
    var r = try startRun()
    r = try insert(1)
    let first = try XCTUnwrap(r.selViewBox)
    r = try insert(2)
    XCTAssertEqual(r.imagesTotal, 2)
    XCTAssertEqual(r.assetFiles, 2, "two different pictures, two files")
    XCTAssertEqual(r.selected, 1, "the new one is what is selected")
    let shot = try screenshot(), s = scale(shot, r)
    assertColor(color(shot, at: at(first, 0.40, 0.40), scale: s), quadrants(2)[0], "the second picture covers the first (it is newest, so on top)")
  }

  // MARK: Moving

  func testADragMovesTheImageUnderTheFingerAndTheDropChangesNothing() throws {
    var r = try startRun()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    let before = try screenshot(), s = scale(before, r)
    let inner = box.insetBy(dx: box.width * 0.12, dy: box.height * 0.12)
    // Up and right, staying on the page (a picture past its edge is clipped): on an iPhone at the 0.65 fit the page is 261 points wide.
    let d = r.content.width * r.zoom > 500 ? CGVector(dx: 90, dy: -120) : CGVector(dx: 30, dy: -45)
    let start = CGPoint(x: box.midX, y: box.midY)
    var f = MultiTouch.Finger(start: start, lift: 0)
    var shots: [(CGFloat, Pixels, Readout)] = []
    var looks: [(TimeInterval, () -> Void)] = []
    for k in 1...3 {
      let arrival = 0.4 + Double(k - 1) * 1.8
      f.move(to: CGPoint(x: start.x + d.dx * CGFloat(k) / 3, y: start.y + d.dy * CGFloat(k) / 3), over: 0.4)
      f.hold(until: arrival + 1.4)
      let fraction = CGFloat(k) / 3
      looks.append((arrival + 0.1, { if let shot = try? self.screenshot(), let live = self.currentReadout() { shots.append((fraction, shot, live)) } }))
    }
    MultiTouch.perform([f], settle: 1.0, during: looks)
    XCTAssertEqual(shots.count, 3, "three looks while the finger rested")
    for (fraction, shot, live) in shots {
      XCTAssertTrue(live.selLifted, "lifted while it is dragged (\(live.raw))")
      XCTAssertGreaterThanOrEqual(live.selLayer, 1, "the lifted layer draws the picture")
      XCTAssertGreaterThan(rigidShare(before, shot, in: inner, dx: Double(d.dx * fraction), dy: Double(d.dy * fraction), scale: s), 0.93, "the picture is under the finger's offset (\(fraction))")
      XCTAssertEqual(live.imagesTotal, 1, "none missing or doubled")
    }
    r = try readout(where: { $0.drops == 1 && !$0.selLifted && $0.selImages == 1 }, "the drop was committed")
    XCTAssertEqual(r.undo, 2, "the insert and ONE step for the whole drag")
    XCTAssertEqual(Double(r.selViewBox?.minX ?? 0), Double(box.minX + d.dx), accuracy: 6, "selected where it landed")
    assertSmooth(r, "the drag")
    XCTAssertLessThan(r.dragWorstMs, 5, "a drag step costs \(r.dragWorstMs) ms of CPU, whatever the picture's size")
    try waitForStillScreen()
    let after = try screenshot()
    XCTAssertGreaterThan(rigidShare(before, after, in: inner, dx: Double(d.dx), dy: Double(d.dy), scale: s), 0.95, "the frame after the drop is the picture where the finger left it")
  }

  func testAnImageMovesAloneInkOverItStaysWhereItWasAndStaysOnTop() throws {
    var r = try startRun(extra: Self.penFlags)
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    app.buttons["pen-button"].tap()
    r = try readout(where: { $0.tool == "pen" }, "the pen is in hand")
    let y = box.minY + box.height * 0.75
    MultiTouch.perform([path([CGPoint(x: box.minX - 30, y: y), CGPoint(x: box.midX, y: y), CGPoint(x: box.maxX + 30, y: y)], over: 0.7, hold: 0.2)], settle: 0.8)
    r = try readout(where: { $0.strokes == 1 }, "one stroke across the picture")
    app.buttons["lasso-button"].tap()
    r = try readout(where: { $0.tool == "lasso" }, "the lasso is in hand")
    // A loop round the top 60 % of the picture: more than half of it, none of the line across its bottom quarter.
    try loop(around: CGRect(x: box.minX - 16, y: box.minY - 16, width: box.width + 32, height: box.height * 0.6 + 16))
    r = try readout(where: { $0.selImages == 1 && $0.selected == 1 }, "the picture alone is selected (the ink is not)")
    let s = scale(try screenshot(), r)
    var f = MultiTouch.Finger(start: at(box, 0.5, 0.3), lift: 0)
    f.move(to: CGPoint(x: at(box, 0.5, 0.3).x + 25, y: at(box, 0.5, 0.3).y + 30), over: 0.5)
    f.hold(until: 0.9)
    MultiTouch.perform([f], settle: 1.0)
    r = try readout(where: { $0.drops == 1 && !$0.selLifted }, "moved")
    XCTAssertEqual(r.strokes, 1)
    try waitForStillScreen()
    let after = try screenshot()
    // The line is where it was, white, over the picture and beyond its edges.
    for x in [box.minX - 20, box.midX, box.maxX - 30, box.maxX + 20] {
      let c = color(after, at: CGPoint(x: x, y: y), scale: s)
      XCTAssertGreaterThan(c.0, 215, "ink at x = \(x) is still there and on top of the picture (\(c))")
      XCTAssertGreaterThan(c.1, 215)
    }
    // The picture is a little lower and to the right: its top-left quadrant is under (box + offset).
    assertColor(color(after, at: CGPoint(x: box.minX + box.width * 0.4 + 25, y: box.minY + box.height * 0.4 + 30), scale: s), quadrants(1)[0], "the picture moved")
    XCTAssertEqual(r.undo, 3, "insert, stroke, move")
  }

  func testPenWritesOnTopOfAPictureAndTheEraserLeavesThePictureAlone() throws {
    var r = try startRun(extra: Self.penFlags + ["-RAVENINK_ERASER", "size=40,mode=stroke"])
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    app.buttons["pen-button"].tap()
    let y = box.minY + box.height * 0.75
    MultiTouch.perform([path([CGPoint(x: box.minX + 10, y: y), CGPoint(x: box.maxX - 10, y: y)], over: 0.6, hold: 0.2)], settle: 0.8)
    r = try readout(where: { $0.strokes == 1 }, "the pen wrote on the picture")
    var shot = try screenshot()
    var s = scale(shot, r)
    XCTAssertGreaterThan(color(shot, at: CGPoint(x: box.midX, y: y), scale: s).0, 215, "white ink over the picture")
    app.buttons["eraser-button"].tap()
    r = try readout(where: { $0.tool == "eraser" }, "the eraser is in hand")
    // A sweep across the whole picture and the ink.
    MultiTouch.perform([path([CGPoint(x: box.minX - 20, y: y), CGPoint(x: box.midX, y: y), CGPoint(x: box.maxX + 20, y: y)], over: 0.7, hold: 0.2)], settle: 1.0)
    r = try readout(where: { $0.strokes == 0 }, "the ink was erased")
    XCTAssertEqual(r.imagesTotal, 1, "the picture was not")
    try waitForStillScreen()
    shot = try screenshot()
    s = scale(shot, r)
    assertColor(color(shot, at: at(box, 0.40, 0.40), scale: s), quadrants(1)[0], "the picture is as it was")
    assertColor(color(shot, at: at(box, 0.40, 0.70), scale: s), quadrants(1)[2], "also where the eraser passed")
  }

  // MARK: Resizing and turning

  func testACornerHandleResizesAboutTheOppositeCornerAndKeepsTheAspect() throws {
    var r = try startRun()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    let grab = CGPoint(x: box.maxX, y: box.maxY)
    var f = MultiTouch.Finger(start: grab, lift: 0)
    f.move(to: CGPoint(x: grab.x + box.width * 0.2, y: grab.y + box.height * 0.2), over: 0.7)   // 1.2 along the diagonal
    f.hold(until: 1.1)
    MultiTouch.perform([f], settle: 1.0)
    r = try readout(where: { $0.drops == 1 && !$0.selLifted && $0.selImages == 1 }, "resized")
    let after = try XCTUnwrap(r.selViewBox)
    XCTAssertEqual(Double(after.minX), Double(box.minX), accuracy: 4, "the top-left corner did not move")
    XCTAssertEqual(Double(after.minY), Double(box.minY), accuracy: 4)
    XCTAssertEqual(Double(after.width / box.width), 1.2, accuracy: 0.03)
    XCTAssertEqual(Double(after.width / after.height), Double(box.width / box.height), accuracy: 0.02, "aspect kept")
    try waitForStillScreen()
    let shot = try screenshot(), s = scale(shot, r)
    assertColor(color(shot, at: at(after, 0.60, 0.65), scale: s), quadrants(1)[3], "the picture was scaled with its box")
    XCTAssertEqual(r.undo, 2)
  }

  // MARK: Undo and redo

  func testUndoAndRedoOfInsertMoveAndResize() throws {
    var r = try startRun(extra: ["-RAVENINK_CALIBRATION", "1"])
    r = try insert()
    var box = try XCTUnwrap(r.selViewBox)
    var f = MultiTouch.Finger(start: CGPoint(x: box.midX, y: box.midY), lift: 0)
    f.move(to: CGPoint(x: box.midX + 60, y: box.midY + 50), over: 0.5)
    f.hold(until: 0.9)
    MultiTouch.perform([f], settle: 0.8)
    r = try readout(where: { $0.drops == 1 && !$0.selLifted }, "moved")
    box = try XCTUnwrap(r.selViewBox)
    var g = MultiTouch.Finger(start: CGPoint(x: box.maxX, y: box.maxY), lift: 0)
    g.move(to: CGPoint(x: box.maxX - box.width * 0.15, y: box.maxY - box.height * 0.15), over: 0.5)
    g.hold(until: 0.9)
    MultiTouch.perform([g], settle: 0.8)
    r = try readout(where: { $0.drops == 2 && !$0.selLifted }, "resized")
    let final = try XCTUnwrap(r.selViewBox)
    XCTAssertEqual(r.undo, 3)
    for expected in [2, 1, 0] {
      app.buttons["undo-button"].tap()
      r = try readout(where: { $0.undo == expected }, "undone to \(expected)")
    }
    XCTAssertEqual(r.imagesTotal, 0, "everything undone: the picture is gone")
    for expected in [1, 2, 3] {
      app.buttons["redo-button"].tap()
      r = try readout(where: { $0.undo == expected }, "redone to \(expected)")
    }
    XCTAssertEqual(r.imagesTotal, 1)
    try waitForStillScreen()
    let shot = try screenshot(), s = scale(shot, r)
    assertColor(color(shot, at: at(final, 0.40, 0.40), scale: s), quadrants(1)[0], "redone: the picture is where the last edit left it")
    assertColor(color(shot, at: CGPoint(x: final.maxX + 25, y: final.maxY + 25), scale: s), (43, 43, 43), "and not larger", tolerance: 30)
  }

  // MARK: Actions

  func testDuplicateCopyPasteCutAndDeleteWorkOnAPicture() throws {
    var r = try startRun()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    r = try openMenu(r)
    tapMenuEntry("Duplicate")
    r = try readout(where: { $0.imagesTotal == 2 && $0.selected == 1 }, "duplicated: the copy is selected")
    XCTAssertEqual(r.assetFiles, 1, "a copy shares the picture's file")
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.imagesTotal == 1 }, "duplicate undone")
    r = try loop(around: box.insetBy(dx: -16, dy: -16))
    XCTAssertEqual(r.selImages, 1, "the loop round the picture selected it")
    r = try openMenu(r)
    tapMenuEntry("Cut")
    r = try readout(where: { $0.imagesTotal == 0 && $0.selected == 0 && $0.clipboardHasInk }, "cut")
    // Paste where nothing is: a finger held on empty paper offers it.
    hold(CGPoint(x: 40, y: r.origin.y + r.viewport.height * 0.55))
    r = try readout(where: { $0.pasteOffered && $0.menuUp }, "paste offered")
    tapMenuEntry("Paste")
    r = try readout(where: { $0.imagesTotal == 1 && $0.selImages == 1 }, "pasted, selected")
    XCTAssertEqual(r.assetFiles, 1, "still one file")
    r = try openMenu(r)
    tapMenuEntry("Delete")
    r = try readout(where: { $0.imagesTotal == 0 }, "deleted")
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.imagesTotal == 1 }, "delete undone")
  }

  func testTheScreenshotOfASelectedPictureIsRenderedWithThePictureInIt() throws {
    var r = try startRun()
    r = try insert()
    r = try openMenu(r)
    tapMenuEntry("Take Screenshot")
    XCTAssertTrue(app.buttons["ink-screenshot-share"].waitForExistence(timeout: 5), "the screenshot sheet is up")
    app.buttons["ink-screenshot-share"].tap()
    let sheet = app.otherElements["ActivityListView"]
    let appeared = sheet.waitForExistence(timeout: 8) || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 2) || app.buttons["Copy"].waitForExistence(timeout: 2)
    XCTAssertTrue(appeared, "the share sheet is up")
    XCTAssertFalse(app.alerts.count > 0, "no Photos permission alert")
    if let live = currentReadout() { r = live }
    XCTAssertTrue(r.raw.contains("shot=") && !r.raw.contains("shot=none"), "a picture of the selection was rendered")
  }

  // MARK: Pan, zoom, relaunch, memory

  func testThePictureStaysWithItsPageThroughAPinchAndStaysSharpAfterIt() throws {
    var r = try startRun()
    r = try insert()
    let box = try XCTUnwrap(r.selBox)
    MultiTouch.pinch(at: r.screenCentre, from: 80, to: 240, duration: 0.8, settle: 1.4)
    r = try readout(where: { $0.phase == "idle" && $0.zoom > r.zoom * 1.5 && $0.imgPending == 0 }, "zoomed in, the sharper texture arrived")
    XCTAssertEqual(r.selBox, box, "the selection is the same notebook box")
    try waitForStillScreen()
    let shot = try screenshot(), s = scale(shot, r)
    let view = try XCTUnwrap(r.selViewBox)
    // Zoomed in, the box may run off the screen: a point of the picture that is on it still has its quadrant's colour.
    let probe = at(view, 0.40, 0.40)
    if CGRect(origin: r.origin, size: r.viewport).insetBy(dx: 20, dy: 140).contains(probe) {
      assertColor(color(shot, at: probe, scale: s), quadrants(1)[0], "the picture followed the zoom")
    }
    XCTAssertEqual(r.imgPlaceholders, 0)
    MultiTouch.twoFingerDrag(from: r.screenCentre, by: CGVector(dx: -60, dy: -80), duration: 0.6, settle: 1.2)
    r = try atRest("panned")
    XCTAssertEqual(r.selBox, box)
  }

  func testAPictureAndItsEditsSurviveARelaunch() throws {
    UIPasteboard.general.items = []   // an empty clipboard: no "paste" menu in one screenshot and not the other
    let name = "images-\(UUID().uuidString.prefix(8))"
    let extra = ["-RAVENINK_NOTEBOOK", name]
    var r = try startRun(extra: extra + ["-RAVENINK_FRESH", "1"])
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    var f = MultiTouch.Finger(start: CGPoint(x: box.midX, y: box.midY), lift: 0)
    // Up and right: on a phone the picture starts against page 1's bottom edge (the middle of its shorter view is near it), and a move down
    // would take it across the gap.
    f.move(to: CGPoint(x: box.midX + 50, y: box.midY - 70), over: 0.5)
    f.hold(until: 0.9)
    MultiTouch.perform([f], settle: 0.8)
    r = try readout(where: { $0.drops == 1 && !$0.selLifted }, "moved")
    let moved = try XCTUnwrap(r.selViewBox)
    tap(CGPoint(x: 40, y: r.origin.y + r.viewport.height * 0.8))   // deselect
    r = try readout(where: { $0.selected == 0 && $0.raw.contains("unsaved=0") && $0.saves >= 1 }, "saved", timeout: 15)
    try waitForStillScreen()
    let saved = try screenshot(), s = scale(saved, r)
    app.terminate()
    r = try launch(extra: Self.flags + extra)
    r = try readout(where: { $0.imagesTotal == 1 }, "the picture is back")
    r = try readout(where: { $0.images >= 1 && $0.imgPlaceholders == 0 && $0.imgPending == 0 }, "its texture was decoded again from the file", timeout: 20)
    XCTAssertEqual(r.assetFiles, 1)
    try waitForStillScreen()
    let reopened = try screenshot()
    assertColor(color(reopened, at: at(moved, 0.40, 0.40), scale: s), quadrants(1)[0], "where the move left it")
    let toolbar = ["pen-button", "eraser-button", "lasso-button", "image-button", "pdf-button", "undo-button", "redo-button", "pencil-only-toggle", "ink-menu", "latency-menu", "hud-toggle"]
      .map { app.buttons[$0] }.filter { $0.exists }.map { $0.frame.insetBy(dx: -6, dy: -6) }
    var changed = 0
    // The notebook's view only: the app's rows above it show the session (undo is off after a relaunch), not the page.
    for y in max(120, Int((r.origin.y * s).rounded(.up))) ..< saved.height {
      for x in 0..<saved.width {
        let i = (y * saved.width + x) * 4
        if abs(Int(saved.data[i]) - Int(reopened.data[i])) > 12 {
          let p = CGPoint(x: Double(x) / s, y: Double(y) / s)
          if !toolbar.contains(where: { $0.contains(p) }) { changed += 1 }
        }
      }
    }
    XCTAssertLessThan(changed, 400, "the page looks the same after a relaunch (\(changed) pixels differ)")
  }

  /// A picture another app copied (PNG, JPEG, HEIC: the system pasteboard is shared with the test runner on the simulator) is offered by a
  /// finger held on empty paper and pasted where the tap was, selected; the system's "allow paste" question is answered when it comes.
  func testAPictureOnThePasteboardIsPastedWhereTheTapWas() throws {
    let picture = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400), format: {
      let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f
    }()).image { c in
      UIColor(red: 0.9, green: 0.15, blue: 0.15, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
      UIColor(red: 0.15, green: 0.3, blue: 0.9, alpha: 1).setFill(); c.fill(CGRect(x: 300, y: 0, width: 300, height: 400))
    }
    func heic(_ image: UIImage) -> Data? {
      let out = NSMutableData()
      guard let cg = image.cgImage, let d = CGImageDestinationCreateWithData(out, "public.heic" as CFString, 1, nil) else { return nil }
      CGImageDestinationAddImage(d, cg, nil)
      return CGImageDestinationFinalize(d) ? out as Data : nil
    }
    var kinds: [(String, Data)] = [("public.png", picture.pngData()!), ("public.jpeg", picture.jpegData(compressionQuality: 0.9)!)]
    if let h = heic(picture) { kinds.append(("public.heic", h)) }
    // The simulator's pasteboard outlives the test: leave it empty (a picture on it makes a hold on empty paper offer "paste" in later tests).
    defer { UIPasteboard.general.items = [] }
    var r = try launch(extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso"])
    for (n, (type, data)) in kinds.enumerated() {
      UIPasteboard.general.setData(data, forPasteboardType: type)
      let spot = CGPoint(x: r.screenCentre.x, y: r.screenCentre.y - 40)
      hold(spot)
      r = try readout(where: { $0.pasteOffered && $0.menuUp }, "paste offered for \(type)")
      tapMenuEntry("Paste")
      let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
      if allow.waitForExistence(timeout: 3) { allow.tap() }
      r = try readout(where: { $0.imported == n + 1 && $0.selImages == 1 && $0.imgPending == 0 && $0.imgPlaceholders == 0 }, "\(type) pasted", timeout: 20)
      let box = try XCTUnwrap(r.selViewBox)
      XCTAssertEqual(Double(box.midX), Double(spot.x), accuracy: 30, "\(type): centred on the tap")
      XCTAssertEqual(Double(box.width / box.height), 1.5, accuracy: 0.02, "\(type): its own aspect")
      try waitForStillScreen()
      let shot = try screenshot(), s = scale(shot, r)
      assertColor(color(shot, at: at(box, 0.25, 0.5), scale: s), (230, 38, 38), "\(type): its left half")
      assertColor(color(shot, at: at(box, 0.75, 0.5), scale: s), (38, 77, 230), "\(type): its right half")
      r = try openMenu(r)
      tapMenuEntry("Delete")   // the next tap lands on empty paper again (the file stays: undo may want it)
      r = try readout(where: { $0.selected == 0 && $0.imagesTotal == 0 }, "deleted")
    }
    XCTAssertEqual(r.assetFiles, kinds.count)
    XCTAssertEqual(r.importFailures, 0)
  }

  /// The owner's flow: Take Screenshot, Copy from the share sheet, then paste: a held finger on empty paper offers "paste" for the screenshot's picture
  /// (an image from the share sheet's Copy, not ravenink ink) and it lands as a page image at the held point, selected, one undo step.
  func testAScreenshotCopiedFromTheShareSheetIsPastedAsAPageImage() throws {
    defer { UIPasteboard.general.items = [] }
    UIPasteboard.general.items = []
    var r = try launch(extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso", "-RAVENINK_STROKES", "300"])
    let c = r.screenCentre
    let w = min(300, r.viewport.width * 0.45)   // inside an iPhone's page too
    r = try loop(around: CGRect(x: c.x - w / 2, y: c.y - w * 0.4, width: w, height: w * 0.8))
    r = try openMenu(r)
    tapMenuEntry("Take Screenshot")
    XCTAssertTrue(app.buttons["ink-screenshot-share"].waitForExistence(timeout: 5), "the screenshot sheet is up")
    app.buttons["ink-screenshot-share"].tap()
    let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Copy' AND NOT (identifier BEGINSWITH 'ink-')")).firstMatch
    XCTAssertTrue(copy.waitForExistence(timeout: 10), "the share sheet offers Copy")
    copy.tap()
    r = try readout(where: { $0.raw.contains("boardImage=1") }, "the pasteboard holds the screenshot as an image", timeout: 15)
    if app.buttons["ink-screenshot-cancel"].waitForExistence(timeout: 2) { app.buttons["ink-screenshot-cancel"].tap() }
    r = try readout(where: { $0.raw.contains("shotPreview=0") }, "the screenshot sheet is gone")
    // The selection is still up (Cancel and a share keep it): a tap on empty paper clears it, then a hold offers paste.
    let spot = CGPoint(x: r.viewport.width * 0.2, y: c.y + 280)
    tap(spot)
    r = try readout(where: { $0.selected == 0 }, "cleared")
    let before = r.imagesTotal
    hold(spot)
    r = try readout(where: { $0.pasteOffered && $0.menuUp }, "paste offered for the screenshot")
    tapMenuEntry("Paste")
    let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
    if allow.waitForExistence(timeout: 3) { allow.tap() }
    r = try readout(where: { $0.imagesTotal == before + 1 && $0.selImages == 1 && $0.imgPending == 0 }, "the screenshot was pasted as a page image", timeout: 20)
    let box = try XCTUnwrap(r.selViewBox)
    XCTAssertGreaterThan(box.width, 40, "a picture with a size, placed on the page (moved the least that keeps it there)")
    XCTAssertEqual(r.undo, 1, "one undo step")
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.imagesTotal == before }, "undone")
  }

  func testTwentyLargePicturesStayWithinTheMemoryBudgetAtTheFitAndZoomedIn() throws {
    var r = try launch(extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso", "-RAVENINK_TEST_IMAGE", "3000x2000"])
    for n in 1...20 { r = try insert(n) }
    XCTAssertEqual(r.imagesTotal, 20)
    XCTAssertEqual(r.assetFiles, 20, "twenty different pictures")
    XCTAssertEqual(r.importFailures, 0)
    XCTAssertLessThan(r.footprintMB, 1200, "the app stays under 1.2 GB of footprint (\(r.footprintMB) MB)")
    // Zoom in to the greatest: the textures want their sharpest tier, the budget decides what they get.
    MultiTouch.pinch(at: r.screenCentre, from: 60, to: 320, duration: 0.9, settle: 1.6)
    MultiTouch.pinch(at: r.screenCentre, from: 60, to: 320, duration: 0.9, settle: 1.6)
    r = try readout(where: { $0.phase == "idle" && $0.zoom > $0.fit * 3 && $0.imgPending == 0 }, "zoomed in and every wanted texture has arrived", timeout: 40)
    XCTAssertLessThanOrEqual(r.imgBytes, 192 * 1024 * 1024 + 8 * 1024 * 1024, "textures within 192 MB (\(r.imgBytes) bytes)")
    XCTAssertLessThan(r.footprintMB, 1200, "and the app within 1.2 GB (\(r.footprintMB) MB)")
    XCTAssertEqual(r.imagesTotal, 20)
    assertSmooth(r, "the zoom with twenty pictures")
  }
}
