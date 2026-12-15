import XCTest

/// A picture's own controls: the X that removes it, the 0.5 s hold that selects it and opens its menu (Share, Crop), and the non-destructive crop
/// (handles, Done / Cancel, one undo step, persisted, undone by two fingers tapping twice). Driven with fingers on the generated picture of
/// `ImageTests` (`-RAVENINK_TEST_IMAGE`).
final class CropTests: InkTestCase {
  override func setUp() {
    super.setUp()
    panWithTwoFingers = true
  }

  private var imageTests: [String] { ImageTests.flags }

  private func start(extra: [String] = []) throws -> Readout { try launch(extra: imageTests + extra) }

  private func insert() throws -> Readout {
    app.buttons["image-button"].tap()
    return try readout(
      where: { $0.imported >= 1 && $0.selImages >= 1 && !$0.selLifted && $0.imgPending == 0 && $0.imgPlaceholders == 0 && $0.images >= 1 },
      "the picture is in, selected and drawn", timeout: 25)
  }

  private func tap(_ p: CGPoint) {
    var f = MultiTouch.Finger(start: p, lift: 0)
    f.hold(until: 0.08)
    MultiTouch.perform([f], settle: 0.5)
  }

  private func holdFinger(_ p: CGPoint, for seconds: TimeInterval) {
    var f = MultiTouch.Finger(start: p, lift: 0)
    f.hold(until: seconds)
    MultiTouch.perform([f], settle: 0.7)
  }

  private func drag(from a: CGPoint, to b: CGPoint) {
    var f = MultiTouch.Finger(start: a, lift: 0)
    f.move(to: b, over: 0.5)
    f.hold(until: 0.8)
    MultiTouch.perform([f], settle: 0.6)
  }

  private func color(_ shot: Pixels, at p: CGPoint, scale s: Double) -> (Int, Int, Int) {
    let x = min(max(Int(Double(p.x) * s), 0), shot.width - 1), y = min(max(Int(Double(p.y) * s), 0), shot.height - 1)
    let i = (y * shot.width + x) * 4
    return (Int(shot.data[i]), Int(shot.data[i + 1]), Int(shot.data[i + 2]))
  }

  private func isNear(_ a: (Int, Int, Int), _ b: (Int, Int, Int), _ tolerance: Int = 45) -> Bool {
    abs(a.0 - b.0) <= tolerance && abs(a.1 - b.1) <= tolerance && abs(a.2 - b.2) <= tolerance
  }

  private func at(_ box: CGRect, _ fx: CGFloat, _ fy: CGFloat) -> CGPoint { CGPoint(x: box.minX + fx * box.width, y: box.minY + fy * box.height) }

  private func clearSelection(_ r: Readout, _ box: CGRect) throws -> Readout {
    // Empty paper well clear of the picture, inside the notebook's view (screen points: the app's rows are above the view): below it when there
    // is room, else above it.
    let bottom = r.origin.y + r.viewport.height
    let y = box.maxY + 160 < bottom - 60 ? box.maxY + 160 : max(box.minY - 60, r.origin.y + 20)
    tap(CGPoint(x: r.origin.x + r.viewport.width / 2, y: y))
    return try readout(where: { $0.selected == 0 }, "cleared")
  }

  private func twoFingerDoubleTap(at c: CGPoint) {
    var fingers: [MultiTouch.Finger] = []
    for t in [0.0, 0.25] {
      for dx in [CGFloat(-30), 30] {
        var f = MultiTouch.Finger(start: CGPoint(x: c.x + dx, y: c.y), lift: 0, down: t)
        f.hold(until: t + 0.08)
        fingers.append(f)
      }
    }
    MultiTouch.perform(fingers, settle: 0.8)
  }

  // MARK: The X

  func testTheXOnASelectedPictureRemovesItAsOneUndoStep() throws {
    var r = try start()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    let x = app.buttons["ink-picture-remove"]
    XCTAssertTrue(x.waitForExistence(timeout: 3), "a selected picture has an X")
    XCTAssertLessThan(abs(x.frame.midX - (box.minX - 30)), 8, "just left of its top-left corner")
    XCTAssertLessThan(abs(x.frame.midY - (box.minY - 30)), 8, "just above it")
    let undo = r.undo
    x.tap()
    r = try readout(where: { $0.imagesTotal == 0 && $0.selected == 0 }, "removed")
    XCTAssertEqual(r.undo, undo + 1, "one undo step")
    XCTAssertFalse(app.buttons["ink-picture-remove"].isHittable, "no X without a selection")
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.imagesTotal == 1 }, "undone: the picture is back")
    XCTAssertEqual(r.undo, undo)
    r = try clearSelection(r, box)
    XCTAssertFalse(app.buttons["ink-picture-remove"].exists && app.buttons["ink-picture-remove"].isHittable, "an unselected picture has no X")
  }

  /// The X is beside the top-left resize handle, not on it (review: centred on the corner it took the handle's touches, so a resize from the
  /// top-left removed the picture): a drag from that corner resizes about the opposite one and the picture stays.
  func testTheTopLeftHandleStillResizesWithTheXBesideIt() throws {
    var r = try start()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    XCTAssertTrue(app.buttons["ink-picture-remove"].waitForExistence(timeout: 3))
    let undo = r.undo
    drag(from: CGPoint(x: box.minX, y: box.minY), to: CGPoint(x: box.minX - box.width * 0.2, y: box.minY - box.height * 0.2))
    r = try readout(where: { $0.drops == 1 && !$0.selLifted && $0.selImages == 1 }, "resized from the top-left corner")
    XCTAssertEqual(r.imagesTotal, 1, "the picture is still there")
    XCTAssertEqual(r.undo, undo + 1, "one step: the resize")
    let after = try XCTUnwrap(r.selViewBox)
    XCTAssertEqual(Double(after.maxX), Double(box.maxX), accuracy: 4, "the bottom-right corner stayed")
    XCTAssertEqual(Double(after.maxY), Double(box.maxY), accuracy: 4)
    XCTAssertEqual(Double(after.width / box.width), 1.2, accuracy: 0.04)
  }

  // MARK: The hold, Share and the menu's entries

  func testHoldingAPictureSelectsItAndOpensItsMenuWithShareAndCropButNoScreenshot() throws {
    var r = try start()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    r = try clearSelection(r, box)
    holdFinger(CGPoint(x: box.midX, y: box.midY), for: 0.9)
    r = try readout(where: { $0.selImages == 1 && $0.menuUp && !$0.selLifted }, "the hold selected the picture and its menu is up")
    XCTAssertEqual(r.undo, 1, "a hold moves nothing")
    XCTAssertTrue(menuEntry("Cut").waitForExistence(timeout: 3))
    _ = revealMenuEntry("Share")
    _ = revealMenuEntry("Crop")
    XCTAssertFalse(menuEntry("Take Screenshot").exists, "a picture's menu has no screenshot")
    // A short touch is only a tap: no menu. (A tap outside first takes the system's menu down, the next clears the selection.)
    tapMenuEntry("Deselect")
    r = try readout(where: { $0.selected == 0 }, "deselected")
    tap(CGPoint(x: box.midX, y: box.midY))
    r = try readout(where: { $0.selImages == 1 }, "a tap selects")
    XCTAssertFalse(r.menuUp)
  }

  func testShareOpensTheSystemShareSheetDirectlyWithNoPreview() throws {
    var r = try start()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    tap(CGPoint(x: box.midX, y: box.midY))
    r = try readout(where: { $0.menuUp }, "the menu")
    tapMenuEntry("Share")
    let sheet = app.otherElements["ActivityListView"]
    let appeared = sheet.waitForExistence(timeout: 8) || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 2) || app.buttons["Copy"].waitForExistence(timeout: 2)
    XCTAssertTrue(appeared, "the system share sheet is up")
    XCTAssertFalse(app.buttons["ink-screenshot-share"].exists, "no preview sheet in between")
    if let live = Readout(app.staticTexts["ink-readout"].label) { XCTAssertTrue(live.shared) }
  }

  func testTheAreaMenuKeepsTakeScreenshotAndHasNoShareOrCrop() throws {
    // A loop round an empty area with ink: use the stroke-filled page.
    var r = try launch(extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso", "-RAVENINK_STROKES", "300"])
    let c = r.screenCentre
    let rect = CGRect(x: c.x - 120, y: c.y - 120, width: 240, height: 240)
    var points: [CGPoint] = []
    let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    for i in 0..<4 { for k in 0..<8 { let t = CGFloat(k) / 8; let a = corners[i], b = corners[(i + 1) % 4]; points.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) } }
    points.append(corners[0])
    var f = MultiTouch.Finger(start: points[0], lift: 0)
    for p in points.dropFirst() { f.move(to: p, over: 1.6 / Double(points.count)) }
    MultiTouch.perform([f], settle: 0.8)
    r = try readout(where: { $0.selected > 0 && !$0.loopUp }, "selected an area")
    tap(CGPoint(x: c.x, y: c.y))
    r = try readout(where: { $0.menuUp }, "menu")
    _ = revealMenuEntry("Take Screenshot")
    XCTAssertFalse(menuEntry("Share").exists)
    XCTAssertFalse(menuEntry("Crop").exists)
  }

  // MARK: Crop

  private func beginCrop(_ r: Readout) throws -> Readout {
    let box = try XCTUnwrap(r.selViewBox)
    tap(CGPoint(x: box.midX, y: box.midY))
    _ = try readout(where: { $0.menuUp }, "the menu")
    tapMenuEntry("Crop")
    return try readout(where: { $0.cropping }, "crop mode")
  }

  func testCropByDraggingACornerAndDoneIsOneUndoStepAndUndoWidensItAgain() throws {
    var r = try start()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    let undo = r.undo
    r = try beginCrop(r)
    XCTAssertTrue(app.buttons["ink-crop-done"].exists && app.buttons["ink-crop-cancel"].exists)
    XCTAssertFalse(app.buttons["ink-picture-remove"].isHittable, "no X while cropping")
    drag(from: CGPoint(x: box.minX, y: box.minY), to: CGPoint(x: box.minX + box.width * 0.3, y: box.minY + box.height * 0.4))
    r = try readout(where: { ($0.crop?[0] ?? 0) > 0.2 }, "the window follows the finger")
    // The whole picture is still there, dimmed, outside the window; the window itself is bright.
    try waitForStillScreen()
    var shot = try screenshot()
    let s = Double(shot.width) / Double(r.viewport.width)
    let red = (230, 40, 40), green = (40, 200, 70), blue = (50, 90, 235), yellow = (240, 210, 40)   // quadrants of insert 1: TL, TR, BR, BL rotated by 1
    let q = [green, blue, yellow, red]   // reading order: top-left, top-right, bottom-left, bottom-right
    let cut = color(shot, at: at(box, 0.1, 0.1), scale: s)
    XCTAssertFalse(isNear(cut, q[0], 20), "the part outside the window is dimmed (\(cut))")
    XCTAssertGreaterThan(cut.1 + cut.0 + cut.2, 120, "...but still there (\(cut))")
    XCTAssertEqual(r.undo, undo, "nothing is committed before Done")
    app.buttons["ink-crop-done"].tap()
    r = try readout(where: { !$0.cropping && $0.selImages == 1 }, "done")
    XCTAssertEqual(r.undo, undo + 1, "one undo step \"crop image\"")
    let crop = try XCTUnwrap(r.crop)
    XCTAssertEqual(crop[0], 0.3, accuracy: 0.06)
    XCTAssertEqual(crop[1], 0.4, accuracy: 0.06)
    XCTAssertEqual(crop[2], 1, accuracy: 0.001)
    let after = try XCTUnwrap(r.selViewBox)
    XCTAssertEqual(after.width, box.width * 0.7, accuracy: 10, "the shown part is what is left")
    XCTAssertEqual(after.maxX, box.maxX, accuracy: 6, "the part that stays does not move")
    XCTAssertEqual(after.maxY, box.maxY, accuracy: 6)
    try waitForStillScreen()
    shot = try screenshot()
    XCTAssertTrue(isNear(color(shot, at: at(after, 0.12, 0.12), scale: s), q[0]), "the window's top-left shows the part of the picture that was under it")
    XCTAssertTrue(isNear(color(shot, at: at(after, 0.6, 0.6), scale: s), q[3]), "its bottom-right is the bottom-right quadrant")
    XCTAssertFalse(isNear(color(shot, at: at(box, 0.1, 0.1), scale: s), q[0], 60), "the cropped-off part is gone (paper there)")
    app.buttons["undo-button"].tap()
    r = try readout(where: { $0.undo == undo && $0.redo == 1 }, "undone")
    tap(CGPoint(x: box.midX, y: box.midY))   // the undo clears the selection, as every undo does
    r = try readout(where: { $0.selImages == 1 }, "the picture, selected again")
    XCTAssertEqual(try XCTUnwrap(r.crop)[0], 0, accuracy: 0.001, "widened again to the whole picture")
    XCTAssertEqual(try XCTUnwrap(r.selViewBox).width, box.width, accuracy: 6)
  }

  func testCancelLeavesThePictureAsItWas() throws {
    var r = try start()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    let undo = r.undo
    r = try beginCrop(r)
    drag(from: CGPoint(x: box.maxX, y: box.maxY), to: CGPoint(x: box.maxX - box.width * 0.4, y: box.maxY - box.height * 0.4))
    r = try readout(where: { ($0.crop?[2] ?? 1) < 0.8 }, "the window moved")
    app.buttons["ink-crop-cancel"].tap()
    r = try readout(where: { !$0.cropping && $0.selImages == 1 }, "cancelled")
    XCTAssertEqual(r.undo, undo)
    XCTAssertEqual(try XCTUnwrap(r.crop)[2], 1, accuracy: 0.001)
    XCTAssertEqual(try XCTUnwrap(r.selViewBox).width, box.width, accuracy: 4)
  }

  func testTwoFingersTappingTwiceCancelsTheCrop() throws {
    var r = try start()
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    let undo = r.undo
    r = try beginCrop(r)
    drag(from: CGPoint(x: box.minX, y: box.minY), to: CGPoint(x: box.minX + 80, y: box.minY + 60))
    twoFingerDoubleTap(at: CGPoint(x: r.viewport.width / 2, y: min(box.maxY + 200, r.viewport.height - 100)))
    r = try readout(where: { !$0.cropping }, "the crop is dropped")
    XCTAssertEqual(r.undo, undo, "the picture's insert stays: only the crop in progress went")
    XCTAssertEqual(try XCTUnwrap(r.crop)[0], 0, accuracy: 0.001)
  }

  func testACropSurvivesARelaunch() throws {
    UIPasteboard.general.items = []
    let name = "crop-\(UUID().uuidString.prefix(8))"
    let extra = ["-RAVENINK_NOTEBOOK", name]
    var r = try start(extra: extra + ["-RAVENINK_FRESH", "1"])
    r = try insert()
    let box = try XCTUnwrap(r.selViewBox)
    r = try beginCrop(r)
    drag(from: CGPoint(x: box.minX, y: box.minY), to: CGPoint(x: box.minX + box.width * 0.25, y: box.minY + box.height * 0.25))
    app.buttons["ink-crop-done"].tap()
    r = try readout(where: { !$0.cropping && ($0.crop?[0] ?? 0) > 0.15 }, "cropped")
    let crop = try XCTUnwrap(r.crop)
    let shown = try XCTUnwrap(r.selViewBox)
    r = try readout(where: { $0.raw.contains("unsaved=0") && $0.saves >= 1 }, "saved", timeout: 15)
    app.terminate()
    r = try launch(extra: imageTests + extra)
    r = try readout(where: { $0.imagesTotal == 1 }, "the picture is back")
    tap(CGPoint(x: shown.midX, y: shown.midY))
    r = try readout(where: { $0.selImages == 1 }, "selected")
    XCTAssertEqual(try XCTUnwrap(r.crop)[0], crop[0], accuracy: 0.002)
    XCTAssertEqual(try XCTUnwrap(r.crop)[1], crop[1], accuracy: 0.002)
    XCTAssertEqual(try XCTUnwrap(r.selViewBox).width, shown.width, accuracy: 6)
  }
}
