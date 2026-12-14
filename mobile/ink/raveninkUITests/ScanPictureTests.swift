import XCTest

/// A picture's own controls in the app (the library, tabs, the design-G rows above the notebook) and over a scanned page: a picture put on a scanned
/// page is held for its menu, cropped and shared; after a round trip through another tab the crop is still there and the X still removes it.
final class ScanPictureTests: InkTestCase {
  override func setUp() {
    super.setUp()
    // A finger draws here (`ImageTests.flags`: Pencil-only off), so the lasso takes a one-finger drag as a loop and the view does not move; every test class
    // that lets a finger draw pans with two (`slowDrag`, `align`). The tab switch below needs a pan: a reopened notebook starts at its top, and the
    // picture on the scanned page is below the first screen on an iPad (it passed only where the picture happened to be in view).
    panWithTwoFingers = true
  }

  private func launchApp() throws {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_LIBRARY", "1", "-RAVENINK_FRESH", "1", "-RAVENINK_FAKE_SCANS", "1"] + ImageTests.flags
    app.launch()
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

  private func newNotebook() {
    let plus = app.buttons["new-notebook-button"]
    XCTAssertTrue(plus.waitForExistence(timeout: 10))
    plus.tap()
    XCTAssertTrue(app.otherElements["page-pill"].waitForExistence(timeout: 10))
  }

  private func tabs() -> XCUIElementQuery {
    app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-' AND NOT (identifier BEGINSWITH 'tab-close-')"))
  }

  func testAPictureOnAScannedPageIsHeldCroppedSharedAndAfterAnotherTabStillCroppedAndRemovedByItsX() throws {
    try launchApp()
    newNotebook()
    // Scan: two pages after page 1; the view goes to the first scanned page so the picture lands on it.
    app.scanViaMenu()
    var r = try readout(where: { $0.pages == 3 && $0.raw.contains("pdfTotal=2") }, "two scanned pages in", timeout: 20)
    r = try align(CGPoint(x: 300, y: 792 + 18 + 400), to: r.screenCentre)
    XCTAssertTrue(app.otherElements["page-pill"].label.hasPrefix("page 2"), "the first scanned page is in the middle: \(app.otherElements["page-pill"].label)")

    app.revealInToolRow(app.buttons["image-button"]).tap()
    r = try readout(where: { $0.imported >= 1 && $0.selImages >= 1 && !$0.selLifted && $0.imgPending == 0 && $0.images >= 1 }, "the picture is in", timeout: 25)
    let box = try XCTUnwrap(r.selViewBox)
    tap(CGPoint(x: box.midX, y: box.maxY + 200))
    r = try readout(where: { $0.selected == 0 }, "cleared")

    // The hold: its menu (Share, Crop). Crop by the top-left corner, Done.
    holdFinger(CGPoint(x: box.midX, y: box.midY), for: 0.9)
    r = try readout(where: { $0.selImages == 1 && $0.menuUp }, "the hold's menu over a scanned page")
    tapMenuEntry("Crop")
    r = try readout(where: { $0.cropping }, "crop mode")
    drag(from: CGPoint(x: box.minX, y: box.minY), to: CGPoint(x: box.minX + box.width * 0.3, y: box.minY + box.height * 0.3))
    r = try readout(where: { ($0.crop?[0] ?? 0) > 0.15 }, "the window follows the finger")
    app.buttons["ink-crop-done"].tap()
    r = try readout(where: { !$0.cropping && $0.selImages == 1 }, "cropped")
    let crop = try XCTUnwrap(r.crop)
    let shown = try XCTUnwrap(r.selViewBox)
    let where_ = r.pagePoint(under: CGPoint(x: shown.midX, y: shown.midY))   // the cropped picture's middle, a notebook point

    // Share over the scanned page: the system sheet.
    let cropped = try XCTUnwrap(r.selViewBox)
    tap(CGPoint(x: cropped.midX, y: cropped.midY))
    r = try readout(where: { $0.menuUp }, "the menu")
    tapMenuEntry("Share")
    let up = app.otherElements["ActivityListView"].waitForExistence(timeout: 8) || app.buttons["Copy"].waitForExistence(timeout: 2)
    XCTAssertTrue(up, "the share sheet is up")
    if let live = Readout(app.staticTexts["ink-readout"].label) { XCTAssertTrue(live.shared) }
    // Close the sheet (its close button, or a swipe down on a phone).
    // (A sheet on a phone, a popover on an iPad: its close button, else a tap outside it on the left edge of the screen.)
    if app.buttons["Close"].exists { app.buttons["Close"].tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.97)).tap() }
    let sheetGone = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.otherElements["ActivityListView"])], timeout: 6)
    if sheetGone != .completed { app.swipeDown(velocity: .fast) }
    Thread.sleep(forTimeInterval: 1)

    // Another tab, then back: the notebook was saved and opened again; the crop is the same, the X removes the picture as one undo step.
    app.buttons["back-button"].tap()
    newNotebook()
    XCTAssertEqual(tabs().count, 2)
    tabs().element(boundBy: 0).tap()
    r = try readout(where: { $0.pages == 3 && $0.images >= 1 && $0.imgPending == 0 }, "the first notebook again, picture drawn", timeout: 15)
    r = try align(CGPoint(x: where_.x, y: where_.y - Self.pageTop), to: r.screenCentre)
    tap(r.viewPoint(of: where_))
    r = try readout(where: { $0.selImages == 1 }, "selected after the switch")
    let back = try XCTUnwrap(r.crop)
    for i in 0..<4 { XCTAssertEqual(back[i], crop[i], accuracy: 0.002, "the crop survived the save and the reopen") }
    let x = app.buttons["ink-picture-remove"]
    XCTAssertTrue(x.waitForExistence(timeout: 3) && x.isHittable, "the X is there in the reopened tab")
    let undo = r.undo
    x.tap()
    r = try readout(where: { $0.imagesTotal == 0 }, "the X removed the picture")
    XCTAssertEqual(r.undo, undo + 1)
  }
}
