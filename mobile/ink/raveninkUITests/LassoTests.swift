import XCTest
import UIKit

/// The lasso, driven by a finger (the simulator has no Pencil; the app starts with "draw with Pencil only" off, so one finger draws the
/// loop and moves the selection and two move the page). The lasso selects an AREA (what the loop holds, closed by a straight line from
/// its last point to its first): after the lift the area's outline is drawn dashed with small handles on its bounds, no menu is up, and a
/// tap inside the area brings the options up. What these prove is the app's side of the lasso: a loop selects part of a
/// 3 000-stroke page, a drag moves exactly the selection (what is held still while the finger is down is looked at: the area is where the
/// finger put it, the selected ink is there and not where it was, everything else is unchanged), the drop changes no pixel, a corner
/// handle resizes with the ink's widths, the tap menu and its actions and their undo, pan and zoom with a selection up, and the result
/// survives a relaunch.
/// Frame-exact claims (every frame of a drag, no frame with strokes missing or doubled) are in the engine's render tests, which draw
/// each frame and read it back; here the screenshots are taken while the finger rests between moves.
final class LassoTests: InkTestCase {
  static let flags = ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso"]
  static func filled(_ n: Int) -> [String] { flags + ["-RAVENINK_STROKES", "\(n)"] }
  static let penFlags = ["-RAVENINK_PEN", "thickness=3,sensitivity=0,sharpness=0,color=FFFFFF"]
  static let blankPage = ["-RAVENINK_CALIBRATION", "1"]

  override func setUp() {
    super.setUp()
    panWithTwoFingers = true
  }

  // MARK: Helpers

  /// The titles of the system edit menu's entries (Apple's native floating bar: the lasso's options and "paste").
  static let menuTitles = ["Cut", "Copy", "Delete", "Duplicate", "Take Screenshot", "Deselect", "Paste"]

  /// An entry of the native menu, found by its title whatever the system calls the element (menu item or button).
  func menuEntry(_ title: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR identifier == %@", title, title)).firstMatch
  }

  /// The native menu's frame (view points): the union of the entries on show; zero when none is.
  var menuFrame: CGRect {
    Self.menuTitles.map { menuEntry($0) }.filter { $0.exists }.map { $0.frame }.reduce(CGRect.null) { $0.union($1) }.nilIfNull ?? .zero
  }

  /// Taps an entry of the native menu, paging through its "›" (Forward) overflow when the bar cannot show it.
  func tapMenuEntry(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
    revealMenuEntry(title, file: file, line: line).tap()
  }

  /// An entry of the native menu on show, paging through its "›" (Forward) overflow when the bar cannot show it.
  @discardableResult
  func revealMenuEntry(_ title: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
    let entry = menuEntry(title)
    var pages = 0
    while !entry.waitForExistence(timeout: 2) && pages < 4 {
      let more = app.buttons["Forward"]   // the bar's "›" (its accessibility label)
      guard more.exists else { break }
      more.tap()
      pages += 1
    }
    XCTAssertTrue(entry.exists, "\(title) is in the native menu", file: file, line: line)
    return entry
  }

  func path(_ points: [CGPoint], over duration: TimeInterval, hold: TimeInterval = 0) -> MultiTouch.Finger {
    var f = MultiTouch.Finger(start: points[0], lift: 0)
    let step = duration / Double(max(points.count - 1, 1))
    for p in points.dropFirst() { f.move(to: p, over: step) }
    if hold > 0 { f.hold(until: duration + hold) }
    return f
  }

  func rectangle(_ r: CGRect, perSide: Int = 8) -> [CGPoint] {
    let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    var out: [CGPoint] = []
    for i in 0..<4 {
      let a = corners[i], b = corners[(i + 1) % 4]
      for k in 0..<perSide { let t = CGFloat(k) / CGFloat(perSide); out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
    }
    out.append(corners[0])
    return out
  }

  /// A finger loop round `rect` (view points), then waits for the selection.
  @discardableResult
  func lasso(_ rect: CGRect, over duration: TimeInterval = 1.6) throws -> Readout {
    MultiTouch.perform([path(rectangle(rect), over: duration)], settle: 0.8)
    return try readout(where: { $0.selected > 0 && !$0.selLifted && !$0.loopUp }, "the loop selected something")
  }

  /// A tap inside the selected area (its middle), then waits for the options menu.
  @discardableResult
  func openMenu(_ r: Readout) throws -> Readout {
    let b = try XCTUnwrap(r.selViewBox)
    tap(CGPoint(x: b.midX, y: min(max(b.midY, belowToolbar(r) + 16), b.maxY - 8)))
    return try readout(where: { $0.menuUp && $0.selected > 0 }, "a tap inside the area brought the menu up")
  }

  /// A finger resting on `p` for `seconds` (the hold that offers "paste" is recognized after half a second), then lifted.
  func hold(_ p: CGPoint, for seconds: TimeInterval = 1.2) {
    var f = MultiTouch.Finger(start: p, lift: 0)
    f.hold(until: seconds)
    MultiTouch.perform([f], settle: 0.6)
  }

  func tap(_ p: CGPoint) {
    var f = MultiTouch.Finger(start: p, lift: 0)
    f.hold(until: 0.08)
    MultiTouch.perform([f], settle: 0.5)
  }

  func currentReadout() -> Readout? { Readout(app.staticTexts["ink-readout"].label) }

  /// The toolbar's buttons (their frames, view points): left out of picture comparisons (undo turns on and off) and of taps.
  var toolbarFrames: [CGRect] {
    ["pen-button", "eraser-button", "lasso-button", "undo-button", "redo-button", "pencil-only-toggle", "ink-menu", "latency-menu", "hud-toggle"]
      .map { app.buttons[$0] }.filter { $0.exists }.map { $0.frame.insetBy(dx: -6, dy: -6) }
  }

  /// A point of empty paper on page 1: its left margin (the generated strokes keep 30 units clear), below the toolbar (on an iPhone the
  /// page's top corner is under the status bar and the toolbar).
  func emptyPaper(_ r: Readout) -> CGPoint {
    let corner = r.viewPoint(of: CGPoint(x: 5, y: Self.pageTop + 5))
    let first = CGPoint(x: corner.x, y: max(corner.y, belowToolbar(r) + 30))
    // In the page's left margin, clear of the selection's box and its menu (on an iPhone's 261-point page the menu reaches the margin), and
    // out of a finger's reach of its corner handles (24 points: a touch there grabs the corner instead of landing on the paper).
    var avoid: [CGRect] = []
    if let box = r.selViewBox { avoid.append(box.insetBy(dx: -28, dy: -28)) }
    if menuFrame != .zero { avoid.append(menuFrame.insetBy(dx: -12, dy: -12)) }
    let bottom = min(r.viewPoint(of: CGPoint(x: 5, y: Self.pageTop + 787)).y, r.viewport.height - 60)
    var y = first.y
    while y < bottom {
      let p = CGPoint(x: first.x, y: y)
      if !avoid.contains(where: { $0.contains(p) }) { return p }
      y += 10
    }
    return first
  }

  /// The lowest edge of the toolbar's buttons in the top half of the screen (view points).
  func belowToolbar(_ r: Readout) -> CGFloat { toolbarFrames.map { $0.maxY }.filter { $0 < r.viewport.height / 2 }.max() ?? 0 }

  /// Page rect `rectInPage` (page units, page 1) moved down just enough that its top is 16 points below the toolbar: on an iPhone at the
  /// 0.65 fit page 1's top 200 units are under the toolbar, and a loop that starts there is the toolbar's, not the lasso's.
  func clearOfToolbar(_ rectInPage: CGRect, _ r: Readout) -> CGRect {
    let lowest = r.pagePoint(under: CGPoint(x: 0, y: belowToolbar(r) + 16)).y - Self.pageTop
    return rectInPage.offsetBy(dx: 0, dy: max(0, lowest - rectInPage.minY))
  }

  /// A page about as wide as the screen (an iPad at the 0.65 fit) or narrower (an iPhone: 261 points).
  func roomy(_ r: Readout) -> Bool { r.content.width * r.zoom > 500 }

  func scale(_ shot: Pixels, _ r: Readout) -> Double { Double(shot.width) / Double(r.viewport.width) }

  func px(_ rect: CGRect, _ s: Double) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
    (Int(rect.minX * s), Int(rect.minY * s), Int(rect.maxX * s), Int(rect.maxY * s))
  }

  /// Share of the pixels of `area` (device pixels) that show ink (bright against the paper).
  func inkShare(_ shot: Pixels, _ area: (x0: Int, y0: Int, x1: Int, y1: Int)) -> Double {
    var ink = 0, total = 0
    for y in max(area.y0, 0)..<min(area.y1, shot.height) {
      for x in max(area.x0, 0)..<min(area.x1, shot.width) {
        total += 1
        if shot.coverage(x, y) > 0.5 { ink += 1 }
      }
    }
    return total > 0 ? Double(ink) / Double(total) : 0
  }

  /// Of the pixels that show ink in `a` inside `area`, the share that show ink in `b` when moved by (dx, dy) device pixels.
  func movedInkMatches(_ a: Pixels, _ b: Pixels, in area: (x0: Int, y0: Int, x1: Int, y1: Int), dx: Int, dy: Int) -> Double {
    var ink = 0, kept = 0
    for y in max(area.y0, 0)..<min(area.y1, a.height) {
      for x in max(area.x0, 0)..<min(area.x1, a.width) where a.coverage(x, y) > 0.8 {
        let bx = x + dx, by = y + dy
        guard bx >= 0, by >= 0, bx < b.width, by < b.height else { continue }
        ink += 1
        if b.coverage(bx, by) > 0.6 { kept += 1 }
      }
    }
    return ink > 0 ? Double(kept) / Double(ink) : 1
  }

  /// Pixels that differ between two screenshots outside `holes` (view points) and below the toolbar.
  func changedOutside(_ a: Pixels, _ b: Pixels, scale s: Double, holes: [CGRect], top: Int = 120) -> Int {
    let toolbar = toolbarFrames
    var count = 0
    for y in top..<a.height {
      for x in 0..<a.width {
        let i = (y * a.width + x) * 4
        if abs(Int(a.data[i]) - Int(b.data[i])) <= 2 { continue }
        let p = CGPoint(x: Double(x) / s, y: Double(y) / s)
        if holes.contains(where: { $0.contains(p) }) || toolbar.contains(where: { $0.contains(p) }) { continue }
        count += 1
      }
    }
    return count
  }

  /// Where the selection's accent-coloured corner handles are on a screenshot: their left, right and bottom extremes (view points), or nil
  /// (the handles sit on the area's bounds; the outline itself is white and dashed).
  func outline(_ shot: Pixels, _ r: Readout) -> (left: Double, right: Double, bottom: Double)? {
    let s = scale(shot, r)
    var minX = Int.max, maxX = -1, maxY = -1
    for y in 100..<shot.height {
      for x in 0..<shot.width {
        let i = (y * shot.width + x) * 4
        let red = Int(shot.data[i]), green = Int(shot.data[i + 1]), blue = Int(shot.data[i + 2])
        // The accent's core (102, 158, 255); the blue ink (101, 180, 241) does not match.
        if abs(red - 102) < 20, abs(green - 158) < 14, blue > 247 { minX = min(minX, x); maxX = max(maxX, x); maxY = max(maxY, y) }
      }
    }
    return maxX < 0 ? nil : (Double(minX) / s, Double(maxX) / s, Double(maxY) / s)
  }

  func selectOnFilledPage(strokes n: Int = 3000, relativeTo rectInPage: CGRect = CGRect(x: 40, y: 60, width: 300, height: 260)) throws -> (Readout, CGRect) {
    let r0 = try launch(extra: Self.filled(n))
    let rectInPage = clearOfToolbar(rectInPage, r0)
    let a = r0.viewPoint(of: CGPoint(x: rectInPage.minX, y: Self.pageTop + rectInPage.minY))
    let rect = CGRect(x: a.x, y: a.y, width: rectInPage.width * r0.zoom, height: rectInPage.height * r0.zoom)
    let r = try lasso(rect)
    return (r, rect)
  }

  // MARK: Selecting and moving

  func testALoopSelectsPartOfA3000StrokePageAndADragMovesExactlyTheSelection() throws {
    let r0 = try launch(extra: Self.filled(3000))
    XCTAssertGreaterThanOrEqual(r0.strokes, 3000)
    let before = try screenshot()
    let inPage = clearOfToolbar(CGRect(x: 40, y: 60, width: 300, height: 260), r0)
    let top = r0.viewPoint(of: CGPoint(x: inPage.minX, y: Self.pageTop + inPage.minY))
    let rect = CGRect(x: top.x, y: top.y, width: 300 * r0.zoom, height: 260 * r0.zoom)
    var r = try lasso(rect)
    XCTAssertGreaterThan(r.selected, 20)
    XCTAssertLessThan(r.selected, r0.strokes / 2, "a loop round part of the page selects part of it (\(r.selected) of \(r0.strokes))")
    let box = try XCTUnwrap(r.selViewBox)
    let s = scale(before, r)
    let boxShot = try screenshot()
    XCTAssertEqual(try XCTUnwrap(outline(boxShot, r)).left, Double(box.minX), accuracy: 12, "the box is drawn where the selection is")
    XCTAssertEqual(try XCTUnwrap(outline(boxShot, r)).right, Double(box.maxX), accuracy: 12)

    // Drag it by (d.x, d.y) in steps with a rest at each: the selection follows the finger exactly and nothing stays behind.
    // Thirds of the offset are whole device pixels (75 and 90 points at 2 px a point): a half-pixel shift of thin ink fails the comparison.
    // On an iPhone's 261-point page a third of that leaves the page (clipped by design): (75, 90) stays on it.
    let d = roomy(r0) ? CGVector(dx: 225, dy: 270) : CGVector(dx: 75, dy: 90)
    let start = CGPoint(x: box.midX, y: box.midY)
    var f = MultiTouch.Finger(start: start, lift: 0)
    var shots: [(CGFloat, Pixels, Readout)] = []
    var looks: [(TimeInterval, () -> Void)] = []
    // Each move takes 0.4 s and is followed by a 1.4 s rest; the look is asked for 0.1 s into the rest (an XCUITest screenshot is taken up to
    // half a second after it is asked for: with short rests the finger was already on its way to the next place).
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
      XCTAssertTrue(live.selLifted, "the selection is lifted while it is dragged (\(live.raw))")
      XCTAssertGreaterThan(live.selLayer, live.selected, "the selection layer draws its instances (\(live.selLayer) for \(live.selected) strokes)")
      let dx = Int(Double(d.dx * fraction) * s), dy = Int(Double(d.dy * fraction) * s)
      let area = px(box, s)
      XCTAssertGreaterThan(movedInkMatches(before, shot, in: area, dx: dx, dy: dy), 0.9, "the selection's ink is under the finger's offset (\(fraction))")
      XCTAssertEqual(live.strokes, r0.strokes, "no stroke missing or doubled in the count")
      let moved = box.offsetBy(dx: d.dx * fraction, dy: d.dy * fraction)
      let changed = changedOutside(before, shot, scale: s, holes: [box.insetBy(dx: -30, dy: -50), moved.insetBy(dx: -30, dy: -50)])
      XCTAssertLessThan(changed, 40, "nothing outside the box, where it was and where it is, changed (\(changed) pixels)")
    }
    r = try readout(where: { $0.drops == 1 && !$0.selLifted && $0.selected > 0 }, "the drop was committed")
    XCTAssertEqual(r.strokes, r0.strokes)
    XCTAssertEqual(r.undo, 1, "ONE undo step for the whole drag")
    XCTAssertEqual(r.selViewBox?.minX ?? 0, Double(box.minX + d.dx), accuracy: 6, "the selection is selected where it landed")
    assertSmooth(r, "the drag")
    XCTAssertLessThan(r.dragWorstMs, 5, "a drag step costs \(r.dragWorstMs) ms of CPU (worst), whatever the number of strokes")
  }

  func testTheFrameAfterTheDropIsTheFrameBefore() throws {
    var (r, _) = try selectOnFilledPage()
    let b = try XCTUnwrap(r.selViewBox)
    let start = CGPoint(x: b.midX, y: b.midY)
    var f = MultiTouch.Finger(start: start, lift: 0)
    f.move(to: CGPoint(x: start.x + 150, y: start.y + 180), over: 0.7)
    f.hold(until: 2.2)
    var held: Pixels?
    var heldReadout: Readout?
    MultiTouch.perform([f], settle: 0.4, during: [(1.6, { held = try? self.screenshot(); heldReadout = self.currentReadout() })])
    r = try readout(where: { $0.drops == 1 && !$0.selLifted }, "dropped")
    let after = try screenshot()
    let before = try XCTUnwrap(held)
    XCTAssertEqual(try XCTUnwrap(heldReadout).selLifted, true)
    // No menu appears after the drop (a UIKit overlay would be a hole): the whole picture must be the same.
    let menu = menuFrame
    let s = scale(after, r)
    let changed = changedOutside(before, after, scale: s, holes: [menu.insetBy(dx: -4, dy: -4)])
    XCTAssertLessThan(changed, 30, "frame after drop vs frame before it, outside the menu: \(changed) pixels differ")
  }

  func testNoMenuAfterTheLiftATapInsideTheAreaShowsItAgainHidesItAndATapOutsideClears() throws {
    var (r, _) = try selectOnFilledPage(strokes: 300)
    XCTAssertEqual(r.undo, 0, "selecting is no undo step")
    XCTAssertFalse(r.menuUp, "no menu comes up by itself (\(r.raw))")
    r = try openMenu(r)
    XCTAssertTrue(menuEntry("Cut").exists && menuEntry("Copy").exists && menuEntry("Delete").exists, "Apple's own menu: Cut, Copy and Delete are on its bar")
    let b = try XCTUnwrap(r.selViewBox)
    XCTAssertTrue(b.insetBy(dx: -300, dy: -300).contains(CGPoint(x: menuFrame.midX, y: menuFrame.midY)), "the menu is next to the area")
    XCTAssertFalse(menuFrame.intersects(b.insetBy(dx: 2, dy: 2)), "the menu is above or below the area, never over it (menu \(menuFrame), area \(b))")
    // Tap again: hidden, the selection stays.
    tap(CGPoint(x: b.midX, y: min(max(b.midY, belowToolbar(r) + 16), b.maxY - 8)))
    r = try readout(where: { !$0.menuUp }, "the second tap hid the menu")
    XCTAssertGreaterThan(r.selected, 0)
    r = try openMenu(r)
    // A tap on empty paper (the margin of the page) clears the selection and with it the menu.
    tap(emptyPaper(r))
    r = try readout(where: { $0.selected == 0 }, "the tap cleared the selection")
    // A tap never offers paste (a hold does), so no menu of any kind is up, whatever the system pasteboard holds from an earlier test.
    XCTAssertFalse(r.menuUp, "the selection's menu is gone and no paste menu came in its place (\(r.raw))")
    XCTAssertFalse(r.pasteOffered)
  }

  func testATapOnAStrokeSelectsNothingAndAnOpenLoopIsClosedByAStraightLine() throws {
    let r0 = try launch(extra: Self.filled(600))
    let inPage = clearOfToolbar(CGRect(x: 40, y: 60, width: 300, height: 260), r0)
    let top = r0.viewPoint(of: CGPoint(x: inPage.minX, y: Self.pageTop + inPage.minY))
    let rect = CGRect(x: top.x, y: top.y, width: 300 * r0.zoom, height: 260 * r0.zoom)
    // A tap on the page where there is ink picks nothing (the lasso selects areas).
    tap(CGPoint(x: rect.midX, y: rect.midY))
    var r = try atRest("tapped")
    XCTAssertEqual(r.selected, 0, "a tap does not pick a stroke")
    // Three sides of the rectangle, lifted before the fourth: the straight line from the last point back to the first closes it.
    let open = Array(rectangle(rect).prefix(3 * 8 + 1))
    MultiTouch.perform([path(open, over: 1.4)], settle: 0.8)
    r = try readout(where: { $0.selected > 0 && !$0.selLifted && !$0.loopUp }, "the open loop selected what its closed shape holds")
    XCTAssertGreaterThan(r.selected, 20)
    XCTAssertFalse(r.menuUp)
    let box = try XCTUnwrap(r.selViewBox)
    XCTAssertEqual(Double(box.width), Double(rect.width), accuracy: 12, "the area is the drawn loop's bounds")
  }

  // MARK: Resize

  func testACornerHandleResizesAndTheInkWidthScalesWithIt() throws {
    let r0 = try launch(extra: Self.flags + Self.penFlags + Self.blankPage)
    var r = try align(CGPoint(x: 300, y: 520), to: r0.screenCentre)
    // A horizontal line, drawn with the pen (thickness 3 units), then selected with a loop round it.
    app.buttons["pen-button"].tap()
    let c = r.screenCentre
    let half = min(80, r.viewport.width / 8)   // room on the screen for the area to double (an iPhone is 402 points wide)
    let a = CGPoint(x: c.x - half, y: c.y), b = CGPoint(x: c.x + half, y: c.y)
    MultiTouch.perform([path([a, b], over: 0.6)], settle: 0.8)
    app.buttons["lasso-button"].tap()
    r = try atRest("the line")
    let thickness0 = try lineThickness(at: CGPoint(x: c.x, y: c.y), r)   // measured before: the overlay is drawn over the ink's edge
    r = try lasso(CGRect(x: c.x - half - 10, y: c.y - 24, width: 2 * half + 20, height: 48))
    XCTAssertEqual(r.selected, 1, "the loop selected the line")
    let box = try XCTUnwrap(r.selViewBox)
    let w0 = Double(box.width)
    // Drag the bottom-right corner of the area's bounds out along the diagonal to twice the area.
    let corner = CGPoint(x: box.maxX, y: box.maxY)
    var f = MultiTouch.Finger(start: corner, lift: 0)
    f.move(to: CGPoint(x: box.minX + (corner.x - box.minX) * 2, y: box.minY + (corner.y - box.minY) * 2), over: 0.8)
    f.hold(until: 1.2)
    MultiTouch.perform([f], settle: 0.8)
    r = try readout(where: { $0.drops == 1 && !$0.selLifted }, "the resize dropped")
    let factor = Double(try XCTUnwrap(r.selViewBox).width) / w0
    XCTAssertEqual(factor, 2, accuracy: 0.15, "the area doubled")
    XCTAssertEqual(r.undo, 2, "the line and the resize")
    // The widths scale with the ink: on the glass, with the selection cleared (a tap on empty paper well below the line).
    let after = try XCTUnwrap(r.selViewBox)
    tap(CGPoint(x: after.midX, y: min(after.maxY + 200, r.viewport.height - 100)))
    r = try readout(where: { $0.selected == 0 }, "cleared")
    let thickness1 = try lineThickness(at: CGPoint(x: after.midX, y: after.midY), r)
    XCTAssertEqual(thickness1, thickness0 * factor, accuracy: 1.5, "the line on the glass is \(thickness1) pt thick, \(factor) x \(thickness0)")
  }

  /// The vertical thickness (view points) of the ink column at `p` (the middle of a horizontal line), found around view y `y` (default p.y).
  func lineThickness(at p: CGPoint, _ r: Readout, around y: Double? = nil) throws -> Double {
    let shot = try screenshot()
    let s = scale(shot, r)
    let x = Int(Double(p.x) * s), centre = Int((y ?? Double(p.y)) * s)
    var top = centre, bottom = centre
    while top > 0, shot.coverage(x, top - 1) > 0.5 { top -= 1 }
    while bottom < shot.height - 1, shot.coverage(x, bottom + 1) > 0.5 { bottom += 1 }
    return Double(bottom - top + 1) / s
  }

  // MARK: Another page

  func testADragOntoAnotherPageMovesTheSelectionThere() throws {
    let r0 = try launch(pages: 3, extra: Self.flags + Self.penFlags + Self.blankPage)
    // Zoom in so the end of page 1 and the start of page 2 are on the screen together, with the gap in the middle.
    MultiTouch.pinch(at: r0.screenCentre, from: 60, to: 120, duration: 0.8, settle: 1.4)
    var r = try atRest("zoomed")
    r = try align(CGPoint(x: 300, y: 792 + 10), to: r.screenCentre)   // the bottom of page 1, the gap just below
    app.buttons["pen-button"].tap()
    let low = r.viewPoint(of: CGPoint(x: 300, y: Self.pageTop + 730))
    MultiTouch.perform([path([CGPoint(x: low.x - 50, y: low.y), CGPoint(x: low.x + 50, y: low.y)], over: 0.5)], settle: 0.8)
    app.buttons["lasso-button"].tap()
    r = try lasso(CGRect(x: low.x - 70, y: low.y - 18, width: 140, height: 36))
    XCTAssertEqual(r.selected, 1, "the loop selected the line")
    let box = try XCTUnwrap(r.selBox)
    XCTAssertLessThan(box.maxY, Self.pageTop + 792 + 1, "it is on page 1")
    let b = try XCTUnwrap(r.selViewBox)
    // Drag it down by the height of the rest of page 1, the gap and some of page 2.
    let down = CGFloat((792 - 730 + 18 + 60) * r.zoom)
    var f = MultiTouch.Finger(start: CGPoint(x: b.midX, y: b.midY), lift: 0)
    f.move(to: CGPoint(x: b.midX, y: b.midY + down), over: 0.9)
    f.hold(until: 1.3)
    MultiTouch.perform([f], settle: 0.8)
    r = try readout(where: { $0.drops == 1 && !$0.selLifted }, "dropped on page 2")
    let landed = try XCTUnwrap(r.selBox)
    XCTAssertGreaterThan(landed.minY, Self.pageTop + 792 + 18, "the selection is on page 2 now (\(landed))")
    XCTAssertEqual(landed.minY - box.minY, Double(down) / r.zoom, accuracy: 4, "it moved by exactly the finger's travel")
    XCTAssertEqual(r.undo, 2)
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.undo == 1 }, "undone")
    XCTAssertEqual(r.selected, 0, "an undo ends the selection")
    app.buttons["redo-button"].tap()
    r = try readout(where: { $0.undo == 2 }, "redone")
  }

  // MARK: The actions

  func testDeleteCutPasteDuplicateAndEachOnesUndoAndRedo() throws {
    var (r, _) = try selectOnFilledPage(strokes: 600)
    let total = r.strokes
    let n = r.selected
    func state(_ what: String, _ predicate: @escaping (Readout) -> Bool) throws -> Readout { try readout(where: predicate, what) }

    try openMenu(r)
    tapMenuEntry("Delete")
    r = try state("deleted") { $0.strokes == total - n && $0.selected == 0 }
    XCTAssertEqual(r.undo, 1)
    app.buttons["undo-button"].tap()
    r = try state("delete undone") { $0.strokes == total && $0.undo == 0 }
    app.buttons["redo-button"].tap()
    r = try state("delete redone") { $0.strokes == total - n }
    app.buttons["undo-button"].tap()
    r = try state("back") { $0.strokes == total }

    // Duplicate: the copies are selected, a little off.
    let r1 = try lasso(CGRect(x: r.viewPoint(of: CGPoint(x: 40, y: Self.pageTop + 60)).x, y: r.viewPoint(of: CGPoint(x: 40, y: Self.pageTop + 60)).y, width: 300 * r.zoom, height: 260 * r.zoom))
    try openMenu(r1)
    tapMenuEntry("Duplicate")
    r = try state("duplicated") { $0.strokes == total + r1.selected && $0.selected == r1.selected }
    app.buttons["undo-button"].tap()
    r = try state("duplicate undone") { $0.strokes == total }

    // Copy changes nothing; cut removes; a hold on empty paper offers paste; paste puts them back as the selection.
    let r2 = try lasso(CGRect(x: r.viewPoint(of: CGPoint(x: 40, y: Self.pageTop + 60)).x, y: r.viewPoint(of: CGPoint(x: 40, y: Self.pageTop + 60)).y, width: 300 * r.zoom, height: 260 * r.zoom))
    try openMenu(r2)
    tapMenuEntry("Copy")
    r = try state("copied") { $0.clipboardHasInk && !$0.menuUp }
    XCTAssertEqual(r.strokes, total)
    try openMenu(r)
    tapMenuEntry("Cut")
    r = try state("cut") { $0.strokes == total - r2.selected && $0.selected == 0 }
    tap(emptyPaper(r))
    r = try atRest("tapped empty paper")
    XCTAssertFalse(r.pasteOffered || r.menuUp, "a tap on empty paper does not offer paste, with ink on the clipboard")
    hold(emptyPaper(r))
    r = try state("paste offered by the hold") { $0.pasteOffered && $0.menuUp }
    tapMenuEntry("Paste")
    r = try state("pasted") { $0.strokes == total && $0.selected == r2.selected }
    XCTAssertEqual(r.undo, 2, "the cut and the paste")
    app.buttons["undo-button"].tap()
    r = try state("paste undone") { $0.strokes == total - r2.selected }
    app.buttons["undo-button"].tap()
    r = try state("cut undone") { $0.strokes == total && $0.undo == 0 }
  }

  /// The value of one entry of the readout's `shotMs=render:12,preview:15,...` (milliseconds).
  func shotMs(_ key: String, _ r: Readout) -> Double? {
    guard let list = r.raw.split(separator: " ").first(where: { $0.hasPrefix("shotMs=") }) else { return nil }
    return list.dropFirst(7).split(separator: ",").compactMap { part -> Double? in
      let kv = part.split(separator: ":")
      return kv.count == 2 && kv[0] == key ? Double(kv[1]) : nil
    }.first
  }

  /// Take Screenshot as Goodnotes does it: a native form sheet (navigation bar: Cancel, "Screenshot", a share button; the picture on a light
  /// grey body) and, from the share button, the system's activity sheet.
  func testTheScreenshotIsANativeSheetWithCancelAndShareAndShareOpensTheSystemSheetWithoutAskingForPhotos() throws {
    var (r, _) = try selectOnFilledPage(strokes: 300)
    try openMenu(r)
    tapMenuEntry("Take Screenshot")
    XCTAssertTrue(app.navigationBars["Screenshot"].waitForExistence(timeout: 5), "the sheet's navigation bar has the title Screenshot")
    XCTAssertTrue(app.buttons["ink-screenshot-cancel"].exists, "Cancel on the left")
    XCTAssertEqual(app.buttons["ink-screenshot-cancel"].label, "Cancel")
    XCTAssertTrue(app.buttons["ink-screenshot-share"].exists, "a share button on the right")
    XCTAssertFalse(app.buttons["Copy"].exists, "no Copy button of its own: the share sheet has it")
    XCTAssertTrue(app.images["ink-screenshot-image"].exists || app.otherElements["ink-screenshot-image"].exists, "with the picture")
    let bar = app.navigationBars["Screenshot"].frame
    XCTAssertLessThan(app.buttons["ink-screenshot-cancel"].frame.midX, bar.midX)
    XCTAssertGreaterThan(app.buttons["ink-screenshot-share"].frame.midX, bar.midX)
    r = try readout(where: { $0.raw.contains("shotPreview=1") }, "the sheet is up in the readout")
    XCTAssertFalse(r.raw.contains("shot=none"), "a picture was rendered")
    app.buttons["ink-screenshot-share"].tap()
    let sheet = app.otherElements["ActivityListView"]
    let appeared = sheet.waitForExistence(timeout: 8) || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 2) || app.buttons["Copy"].waitForExistence(timeout: 2)
    XCTAssertTrue(appeared, "the share sheet is up")
    XCTAssertFalse(app.alerts.count > 0, "no permission alert: the app asks for no Photos access")
  }

  func testCancelKeepsTheSelectionAndTheSheetCanBeTakenAgain() throws {
    var (r, _) = try selectOnFilledPage(strokes: 300)
    let selected = r.selected
    try openMenu(r)
    tapMenuEntry("Take Screenshot")
    XCTAssertTrue(app.buttons["ink-screenshot-cancel"].waitForExistence(timeout: 5))
    app.buttons["ink-screenshot-cancel"].tap()
    r = try readout(where: { $0.raw.contains("shotPreview=0") }, "cancelled")
    XCTAssertEqual(r.selected, selected, "Cancel keeps the lasso selection")
    XCTAssertFalse(app.navigationBars["Screenshot"].exists)
    r = try openMenu(r)
    tapMenuEntry("Take Screenshot")
    XCTAssertTrue(app.navigationBars["Screenshot"].waitForExistence(timeout: 5), "and it can be taken again")
  }

  /// The numbers of a big selection (3 000 strokes, most of a page): the sheet is presented after one render at the screen's scale, with no
  /// encoding in front of it; the PNG is made meanwhile; the share sheet opens from the bar button.
  func testTheScreenshotSheetComesUpFastOnABigSelection() throws {
    var (r, _) = try selectOnFilledPage(strokes: 3000, relativeTo: CGRect(x: 10, y: 40, width: 590, height: 700))
    try openMenu(r)
    tapMenuEntry("Take Screenshot")
    XCTAssertTrue(app.buttons["ink-screenshot-share"].waitForExistence(timeout: 5))
    r = try readout(where: { self.shotMs("present", $0) != nil && self.shotMs("shown", $0) != nil && self.shotMs("write", $0) != nil }, "the timings are in", timeout: 20)
    app.buttons["ink-screenshot-share"].tap()
    r = try readout(where: { self.shotMs("share", $0) != nil }, "the share sheet was presented", timeout: 20)
    print("SCREENSHOT-TIMINGS shot=\(r.raw.split(separator: " ").first { $0.hasPrefix("shot=") } ?? "") \(r.raw.split(separator: " ").first { $0.hasPrefix("shotMs=") } ?? "")")
    XCTAssertLessThan(try XCTUnwrap(shotMs("present", r)), 150, "the sheet is presented within a render of the tap")
    XCTAssertLessThan(try XCTUnwrap(shotMs("share", r)), 600, "the share sheet opens at once from the bar button")
  }

  // MARK: Two fingers tapping twice = undo

  /// Two fingers side by side on `centre` tapping once per entry of `times` (seconds from the gesture's start; each tap lasts 0.08 s).
  func twoFingerTaps(at centre: CGPoint, times: [TimeInterval], skew: TimeInterval = 0, drift: CGFloat = 0, hold: TimeInterval = 0.08) {
    var fingers: [MultiTouch.Finger] = []
    for t in times {
      for dx in [CGFloat(-30), 30] {
        let late = dx > 0 ? skew : 0   // the second finger lands (and lifts) a little after the first
        var f = MultiTouch.Finger(start: CGPoint(x: centre.x + dx, y: centre.y), lift: 0, down: t + late)
        if drift > 0 { f.move(to: CGPoint(x: centre.x + dx + (dx > 0 ? drift : -drift), y: centre.y + drift / 2), over: hold) } else { f.hold(until: t + late + hold) }
        fingers.append(f)
      }
    }
    MultiTouch.perform(fingers, settle: 0.6)
  }

  func testTwoFingersTappingTwiceUndoesInAnyToolAndOneTapOrAPinchDoesNot() throws {
    let r0 = try launch(extra: Self.flags + Self.penFlags + Self.blankPage)
    var r = try align(CGPoint(x: 300, y: 520), to: r0.screenCentre)
    app.buttons["pen-button"].tap()
    let c = r.screenCentre
    MultiTouch.perform([path([CGPoint(x: c.x - 80, y: c.y), CGPoint(x: c.x + 80, y: c.y)], over: 0.6)], settle: 0.8)
    r = try readout(where: { $0.undo == 1 && $0.strokes >= 1 }, "a stroke was drawn")
    let strokes = r.strokes
    let spot = CGPoint(x: c.x, y: c.y + 200)
    // One two-finger tap: nothing, and no mark.
    twoFingerTaps(at: spot, times: [0])
    r = try atRest("one tap")
    XCTAssertEqual(r.undo, 1, "a single two-finger tap does nothing (and leaves no mark)")
    XCTAssertEqual(r.strokes, strokes)
    // A pinch: zooms, undoes nothing.
    MultiTouch.pinch(at: spot, from: 60, to: 140, duration: 0.8, settle: 1.2)
    r = try readout(where: { $0.phase == "idle" && $0.zoom > r0.zoom * 1.2 }, "zoomed in")
    XCTAssertEqual(r.undo, 1, "a pinch is not a tap")
    XCTAssertEqual(r.strokes, strokes)
    // Two taps in a row: the stroke is undone, in the pen tool, with no redo gesture to bring it back.
    twoFingerTaps(at: CGPoint(x: r.screenCentre.x, y: r.screenCentre.y + 200), times: [0, 0.25])
    r = try readout(where: { $0.undo == 0 }, "two two-finger taps undid the stroke")
    XCTAssertEqual(r.redo, 1)
    XCTAssertEqual(r.strokes, strokes - 1, "the stroke is gone and no mark was added by the fingers")
    // And in the lasso tool as well.
    app.buttons["lasso-button"].tap()
    twoFingerTaps(at: CGPoint(x: r.screenCentre.x, y: r.screenCentre.y + 200), times: [0, 0.25])
    r = try atRest("a double tap with nothing to undo")
    XCTAssertEqual(r.undo, 0)
    XCTAssertEqual(r.redo, 1, "nothing to undo: nothing happens, and it is not a redo")
  }

  /// A loose double tap, as a hand makes it: the fingers drift 14 points apart while they are down and the taps are 0.3 s apart. Recognised on
  /// the first try, and the page does not zoom. (Fingers landing 80 ms apart are in the replay unit tests: the simulator's event synthesizer
  /// delivers a late-landing finger with a phantom touch at the start, so a staggered landing cannot be played here.)
  func testALooseTwoFingerDoubleTapUndoesOnTheFirstTryAndDoesNotZoom() throws {
    let r0 = try launch(extra: Self.flags + Self.penFlags + Self.blankPage)
    var r = try align(CGPoint(x: 300, y: 520), to: r0.screenCentre)
    app.buttons["pen-button"].tap()
    let c = r.screenCentre
    MultiTouch.perform([path([CGPoint(x: c.x - 80, y: c.y), CGPoint(x: c.x + 80, y: c.y)], over: 0.6)], settle: 0.8)
    r = try readout(where: { $0.undo == 1 }, "a stroke was drawn")
    // "Pencil only" on, as with a Pencil in the hand: fingers move the page, they never draw.
    app.buttons["pencil-only-toggle"].tap()
    r = try readout(where: { $0.raw.contains("pencilOnly=1") }, "pencil only is on")
    let zoom = r.zoom, centre = r.centre
    twoFingerTaps(at: CGPoint(x: c.x, y: c.y + 200), times: [0, 0.3], drift: 14, hold: 0.12)
    r = try readout(where: { $0.undo == 0 }, "the loose double tap undid the stroke")
    r = try atRest("after the double tap")
    XCTAssertEqual(r.zoom, zoom, accuracy: zoom * 1e-6, "no zoom")
    XCTAssertEqual(Double(r.centre.x), Double(centre.x), accuracy: 3)
    XCTAssertEqual(Double(r.centre.y), Double(centre.y), accuracy: 3, "and the page is where it was")
  }

  /// Undo by two taps must be immediate on a full page: from the event of the first finger's lift of the second tap to the callback, the undo
  /// call, and the first frame drawn after it (the readout's `undoMs`). 3 000 strokes on the page; the stroke that is undone is one more.
  func testTheDoubleTapUndoIsImmediateOnA3000StrokePage() throws {
    let r0 = try launch(extra: Self.filled(3000) + Self.penFlags)
    var r = r0
    app.buttons["pen-button"].tap()
    let c = r.screenCentre
    MultiTouch.perform([path([CGPoint(x: c.x - 80, y: c.y), CGPoint(x: c.x + 80, y: c.y + 4)], over: 0.6)], settle: 0.8)
    r = try readout(where: { $0.undo == 1 }, "a stroke was drawn")
    let strokes = r.strokes
    app.buttons["pencil-only-toggle"].tap()
    r = try readout(where: { $0.raw.contains("pencilOnly=1") }, "pencil only is on")
    twoFingerTaps(at: CGPoint(x: c.x, y: c.y + 250), times: [0, 0.25], drift: 6, hold: 0.1)
    r = try readout(where: { $0.undo == 0 && $0.raw.contains("undoMs=lift") && !$0.raw.contains("frame:wait") }, "undone and drawn", timeout: 10)
    XCTAssertEqual(r.strokes, strokes - 1)
    let times = r.raw.split(separator: " ").first { $0.hasPrefix("undoMs=") } ?? ""
    print("UNDO-TIMINGS \(times) strokes=\(strokes)")
    func value(_ key: String) -> Double { times.dropFirst(7).split(separator: ",").compactMap { p -> Double? in let kv = p.split(separator: ":"); return kv.count == 2 && kv[0] == key ? Double(kv[1]) : nil }.first ?? .infinity }
    XCTAssertLessThan(value("undo"), 20, "the undo call itself on 3 000 strokes: \(times)")
    XCTAssertLessThan(value("frame"), 60, "the frame that draws the removal starts within a few frames of the recognition: \(times)")
  }

  // MARK: The share sheet's Copy

  /// The share sheet's own Copy puts an IMAGE on the pasteboard (the first build put the PNG's file address there, which nothing can paste).
  func testTheShareSheetsCopyPutsAnImageOnThePasteboard() throws {
    var (r, _) = try selectOnFilledPage(strokes: 300)
    UIPasteboard.general.items = []
    try openMenu(r)
    tapMenuEntry("Take Screenshot")
    XCTAssertTrue(app.buttons["ink-screenshot-share"].waitForExistence(timeout: 5))
    app.buttons["ink-screenshot-share"].tap()
    let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Copy' AND NOT (identifier BEGINSWITH 'ink-')")).firstMatch
    _ = copy.waitForExistence(timeout: 10)
    XCTAssertTrue(copy.exists, "the share sheet offers Copy")
    copy.tap()
    r = try readout(where: { $0.raw.contains("boardImage=1") }, "the pasteboard holds an image", timeout: 15)
    XCTAssertTrue(r.raw.contains("boardImage=1"))
    XCTAssertTrue(r.raw.contains("boardURL=0"), "an image, not the file's address (\(r.raw.split(separator: " ").filter { $0.hasPrefix("board") }))")
  }

  // MARK: Paste is a hold

  func testAHoldOnEmptyPaperOffersPasteAtTheHeldPointAndTravellingTakesItAwayAndAHoldOnTheSelectionDoesNot() throws {
    var (r, _) = try selectOnFilledPage(strokes: 300)
    let total = r.strokes
    let n = r.selected
    r = try openMenu(r)
    tapMenuEntry("Copy")
    r = try readout(where: { $0.clipboardHasInk && !$0.menuUp }, "copied")
    // A hold inside the selected area is the selection's: no paste, the selection stays.
    let b = try XCTUnwrap(r.selViewBox)
    hold(CGPoint(x: b.midX, y: min(max(b.midY, belowToolbar(r) + 16), b.maxY - 8)), for: 1.0)
    r = try atRest("held on the selection")
    XCTAssertFalse(r.pasteOffered, "a hold on the selection offers no paste")
    XCTAssertGreaterThan(r.selected, 0)
    // Elsewhere, with the selection still up: no paste either, and the hold does not take the selection away while the finger rests (a
    // thumb holding the iPad); with "pencil only" off the finger is the lasso's, and its lift is a touch outside that clears, as a tap does.
    var beside = MultiTouch.Finger(start: emptyPaper(r), lift: 0)
    beside.hold(until: 1.2)
    var during: Readout?
    MultiTouch.perform([beside], settle: 0.6, during: [(1.0, { during = self.currentReadout() })])
    XCTAssertEqual(during?.pasteOffered, false, "a hold beside a selection offers no paste")
    XCTAssertGreaterThan(during?.selected ?? 0, 0, "and the selection stays while the finger rests")
    r = try atRest("held beside the selection")
    // Cleared (by that lift); then a hold on empty paper offers paste at the held point, and a finger that travels on takes it away.
    if r.selected > 0 { tap(emptyPaper(r)) }
    r = try readout(where: { $0.selected == 0 && !$0.pasteOffered }, "cleared")
    let spot = emptyPaper(r)
    var f = MultiTouch.Finger(start: spot, lift: 0)
    f.hold(until: 0.9)
    f.move(to: CGPoint(x: spot.x, y: spot.y + 40), over: 0.3)
    f.hold(until: 1.6)
    var offered: Readout?
    MultiTouch.perform([f], settle: 0.6, during: [(0.8, { offered = self.currentReadout() })])
    XCTAssertEqual(offered?.pasteOffered, true, "the hold offered paste after half a second")
    r = try atRest("the finger travelled")
    XCTAssertFalse(r.pasteOffered || r.menuUp, "a finger that moved more than 10 points takes the menu away (\(r.raw))")
    // Held still: the native Paste menu, and Paste lands the ink, undoable.
    hold(emptyPaper(r))
    r = try readout(where: { $0.pasteOffered && $0.menuUp }, "paste offered by the hold")
    tapMenuEntry("Paste")
    r = try readout(where: { $0.strokes == total + n && $0.selected == n }, "pasted")
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.strokes == total }, "paste undone")
  }

  // MARK: Pan and zoom with a selection up

  func testTwoFingersStillPanAndZoomWithASelectionUpAndTheBoxStaysWithThePage() throws {
    var (r, _) = try selectOnFilledPage(strokes: 600)
    let box = try XCTUnwrap(r.selBox)
    r = try openMenu(r)
    MultiTouch.pinch(at: CGPoint(x: r.viewport.width * 0.75, y: r.viewport.height * 0.5), from: 80, to: 200, duration: 0.8, settle: 1.4)
    r = try readout(where: { $0.phase == "idle" && $0.zoom > r.zoom * 1.3 }, "zoomed in")
    XCTAssertEqual(r.selBox, box, "the selection is the same notebook box")
    XCTAssertFalse(r.menuUp, "the pinch took the menu down, and it does not come back by itself")
    XCTAssertEqual(r.selected, try XCTUnwrap(currentReadout()).selected)
    let shot = try screenshot()
    if let vb = r.selViewBox, vb.minX > 20, vb.maxX < r.viewport.width - 20 {
      XCTAssertEqual(try XCTUnwrap(outline(shot, r)).left, Double(vb.minX), accuracy: 14, "the drawn box follows the page through the zoom")
    }
    MultiTouch.twoFingerDrag(from: r.screenCentre, by: CGVector(dx: -80, dy: -120), duration: 0.6, settle: 1.2)
    r = try atRest("panned")
    XCTAssertNotEqual(r.centre, CGPoint(x: 0, y: 0))
    XCTAssertEqual(r.selBox, box)
    XCTAssertFalse(r.menuUp, "the pan took it down too: it comes back only with the next tap")
    if let vb = r.selViewBox, CGRect(origin: .zero, size: r.viewport).insetBy(dx: 40, dy: 120).contains(CGPoint(x: vb.midX, y: vb.midY)) {
      r = try openMenu(r)
      XCTAssertTrue(r.menuUp)
    }
  }

  func testInPencilOnlyModeAFingerOnTheSelectionMovesItAndElsewhereItStillPansThePage() throws {
    var (r, _) = try selectOnFilledPage(strokes: 600)
    app.buttons["pencil-only-toggle"].tap()
    r = try readout(where: { $0.raw.contains("pencilOnly=1") }, "pencil only is on")
    let b = try XCTUnwrap(r.selViewBox)
    // A finger outside the selection pans (the page moves under it).
    let centre0 = r.centre
    let outside = CGPoint(x: r.viewport.width * 0.8, y: min(b.maxY + 120, r.viewport.height - 80))
    // A pan with a rest before the lift (no fling): at the 0.65 fit the page is short enough that a flick carried the
    // selection off the top of the screen, and the finger meant for it landed above the screen.
    MultiTouch.perform([path([outside, CGPoint(x: outside.x, y: outside.y - 90)], over: 0.4, hold: 0.3)], settle: 1.0)
    r = try atRest("panned or at the limit")
    XCTAssertEqual(r.selected > 0, true, "a pan does not clear the selection")
    if r.zoom > r.fit * 1.02 { XCTAssertNotEqual(r.centre.y, centre0.y, "the page moved") }
    // A finger on the selection moves it.
    let inside = try XCTUnwrap(r.selViewBox)
    // In the box but below the toolbar (on an iPhone the pan can carry the box's middle under it).
    let grab = CGPoint(x: inside.midX, y: min(max(inside.midY, belowToolbar(r) + 16), inside.maxY - 8))
    var f = MultiTouch.Finger(start: grab, lift: 0)
    f.move(to: CGPoint(x: grab.x + 90, y: grab.y + 40), over: 0.6)
    f.hold(until: 1.0)
    MultiTouch.perform([f], settle: 0.8)
    r = try readout(where: { $0.drops == 1 && !$0.selLifted }, "the finger moved the selection in pencil-only mode")
    XCTAssertEqual(r.selViewBox?.minX ?? 0, Double(inside.minX + 90), accuracy: 8)
  }

  /// The capsule this menu replaced dropped every tap made while another touch was on the glass (a thumb holding the iPad, a resting
  /// palm): the native menu's entries must work then too. Pencil only is on, so the resting finger is the canvas's (a pan that never moves).
  func testAMenuEntryWorksWhileAnotherFingerRestsOnThePage() throws {
    var (r, _) = try selectOnFilledPage(strokes: 600)
    let total = r.strokes, n = r.selected
    app.buttons["pencil-only-toggle"].tap()
    r = try readout(where: { $0.raw.contains("pencilOnly=1") }, "pencil only is on")
    r = try openMenu(r)
    let entry = revealMenuEntry("Delete")
    let target = CGPoint(x: entry.frame.midX, y: entry.frame.midY)
    // The resting finger: on empty paper away from the area and the menu, down first and still down after the tap.
    let resting = emptyPaper(r)
    var thumb = MultiTouch.Finger(start: resting, lift: 0)
    thumb.hold(until: 1.4)
    var tapFinger = MultiTouch.Finger(start: target, lift: 0, down: 0.6)
    tapFinger.hold(until: 0.7)
    MultiTouch.perform([thumb, tapFinger], settle: 0.8)
    r = try readout(where: { $0.strokes == total - n && $0.selected == 0 }, "Delete worked with a finger resting on the page")
    XCTAssertEqual(r.undo, 1, "one undo step")
  }

  // MARK: Relaunch

  func testTheResultOfAMoveAndADeleteIsSavedAndSurvivesARelaunch() throws {
    let name = "lasso-\(UUID().uuidString.prefix(8))"
    let extra = Self.filled(400) + ["-RAVENINK_NOTEBOOK", name]
    var r = try launch(extra: extra + ["-RAVENINK_FRESH", "1"])
    let inPage = clearOfToolbar(CGRect(x: 40, y: 60, width: 300, height: 260), r)
    let top = r.viewPoint(of: CGPoint(x: inPage.minX, y: Self.pageTop + inPage.minY))
    let small = !roomy(r)
    r = try lasso(CGRect(x: top.x, y: top.y, width: 300 * r.zoom, height: 260 * r.zoom))
    let total = r.strokes
    let n = r.selected
    let b = try XCTUnwrap(r.selViewBox)
    var f = MultiTouch.Finger(start: CGPoint(x: b.midX, y: b.midY), lift: 0)
    // (Within page 1 on an iPhone's 261-point page too.)
    f.move(to: CGPoint(x: b.midX + (small ? 50 : 120), y: b.midY + (small ? 60 : 200)), over: 0.7)
    f.hold(until: 1.1)
    MultiTouch.perform([f], settle: 0.8)
    r = try readout(where: { $0.drops == 1 && !$0.selLifted }, "moved")
    XCTAssertFalse(r.menuUp, "a move hides the menu")
    r = try openMenu(r)
    tapMenuEntry("Delete")
    r = try readout(where: { $0.strokes == total - n }, "deleted")
    tap(emptyPaper(r))
    r = try readout(where: { $0.raw.contains("unsaved=0") && $0.saves >= 1 }, "saved", timeout: 15)
    let saved = try screenshot()
    let pasteMenu = menuFrame == .zero ? CGRect.zero : menuFrame.insetBy(dx: -4, dy: -4)
    let strokes = r.strokes
    app.terminate()
    r = try launch(extra: extra)
    // Launch content is saved only on pages that were changed (`applyLaunchContent`): page 1 (moved and deleted on) is in the file, the
    // generated page 2 below it, which is in view at the fit, is not, so it reopens empty.
    // (Page 1 had 400; the generated pages in view, one on an iPad and two on an iPhone, are not in the file.)
    XCTAssertEqual(r.strokes, 400 - n, "page 1's strokes are as they were left (\(r.raw); \(strokes) before the relaunch)")
    let reopened = try screenshot()
    let s = scale(reopened, r)
    let pageTwo = r.viewPoint(of: CGPoint(x: 0, y: Self.pageTop + 792))
    let below = CGRect(x: 0, y: Double(pageTwo.y), width: Double(r.viewport.width), height: Double(r.viewport.height))
    XCTAssertLessThan(changedOutside(saved, reopened, scale: s, holes: [below, pasteMenu]), 60, "and page 1 looks the same after a relaunch")
  }

  // MARK: Frame budget with thousands of strokes carried

  func dragEverything(strokes n: Int, what: String) throws {
    let r0 = try launch(extra: Self.filled(n))
    // A loop just inside the page's edge: every stroke is inside it.
    // The top edge stays below the toolbar (y 14...40): a finger that lands on it is the toolbar's, and the path was no loop.
    // (On an iPhone the toolbar sits below the Dynamic Island, down to y 100, over page 1's top 200 units at the 0.65 fit.)
    let tl = r0.viewPoint(of: CGPoint(x: 6, y: max(Self.pageTop + 6, r0.pagePoint(under: CGPoint(x: 0, y: max(64, belowToolbar(r0) + 16))).y)))
    // The bottom edge stays 50 points clear of the screen's edge (the system's home-indicator zone: a finger path through it was not a loop).
    let br = r0.viewPoint(of: CGPoint(x: 606, y: min(Self.pageTop + 786, r0.pagePoint(under: CGPoint(x: 0, y: r0.viewport.height - 50)).y)))
    var r = try lasso(CGRect(x: tl.x, y: tl.y, width: br.x - tl.x, height: br.y - tl.y), over: 2.2)
    // Nearly all the strokes the loop could reach (all of them on an iPad; the part of the page below the toolbar on an iPhone).
    let reach = Double(r0.pagePoint(under: br).y - r0.pagePoint(under: tl).y) / 792
    XCTAssertGreaterThan(Double(r.selected), Double(n) * 0.9 * min(1, reach + 0.02), "the loop took nearly all of the \(n) strokes it went round (\(r.selected), \(reach) of the page)")
    print("\(what): selecting \(r.selected) strokes took \(r.selectMs) ms")
    let b = try XCTUnwrap(r.selViewBox)
    var f = MultiTouch.Finger(start: CGPoint(x: b.midX, y: b.midY), lift: 0)
    f.move(to: CGPoint(x: b.midX - 40, y: b.midY - 60), over: 1.6)
    f.move(to: CGPoint(x: b.midX + 40, y: b.midY + 60), over: 1.6)
    f.hold(until: 3.5)
    MultiTouch.perform([f], settle: 0.6)
    r = try readout(where: { $0.drops == 1 && !$0.selLifted }, "\(what): dropped", timeout: 20)
    print("\(what): lift \(r.liftMs) ms, drag step mean \(r.dragMs) ms (worst \(r.dragWorstMs)), drop \(r.dropMs) ms, frames worst gap \(r.worstMs) ms, work \(r.workMs) ms")
    assertSmooth(r, "dragging \(r.selected) strokes (\(what))")
    XCTAssertLessThan(r.dragWorstMs, 5, "a drag step costs one uniform, not the strokes: \(r.dragWorstMs) ms")
    XCTAssertLessThan(r.dropMs, Double(ProcessInfo.processInfo.environment["RAVENINK_DROP_BUDGET_MS"] ?? "") ?? 40, "the drop's store edit: \(r.dropMs) ms")
    XCTAssertEqual(r.undo, 1)
  }

  func testDraggingThreeThousandSelectedStrokesKeepsTheFrameBudget() throws { try dragEverything(strokes: 3000, what: "3 000 strokes") }

  func testDraggingTenThousandSelectedStrokesKeepsTheFrameBudget() throws { try dragEverything(strokes: 10000, what: "10 000 strokes") }
}

private extension CGRect {
  var nilIfNull: CGRect? { isNull ? nil : self }
}
