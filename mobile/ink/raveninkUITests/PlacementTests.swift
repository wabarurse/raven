import XCTest

/// Where the system's pieces land inside the app's chrome (the navigation, tab and tool rows above the notebook's view): the native edit menu of
/// a selection in the middle of the view and of one at the very top of it, and the photo strip's popover anchored to the tool row's image
/// button. Screen points throughout; a screenshot of each goes to /tmp/ravenink-shots.
final class PlacementTests: InkTestCase {
  private static let flags = ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso", "-RAVENINK_TEST_IMAGE", "1200x800"]
  private func startRun() throws -> Readout { try launch(extra: Self.flags) }
  private func photosRun(_ mode: String) throws -> Readout {
    try launch(extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso", "-RAVENINK_FAKE_PHOTOS", mode])
  }
  private func insert() throws -> Readout {
    app.revealInToolRow(app.buttons["image-button"]).tap()
    return try readout(where: { $0.imported >= 1 && $0.selImages >= 1 && !$0.selLifted && $0.imgPending == 0 && $0.images >= 1 }, "the picture is in", timeout: 25)
  }
  private func tap(_ p: CGPoint) {
    var f = MultiTouch.Finger(start: p, lift: 0)
    f.hold(until: 0.08)
    MultiTouch.perform([f], settle: 0.5)
  }

  private func save(_ name: String) {
    let directory = URL(fileURLWithPath: "/tmp/ravenink-shots")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let shot = XCUIScreen.main.screenshot()
    try? shot.pngRepresentation.write(to: directory.appendingPathComponent(name + "-" + (UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone") + ".png"))
    let attachment = XCTAttachment(screenshot: shot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testTheNativeMenuOfASelectionStaysOnTheScreenAndOffTheAreaWithTheRowsAbove() throws {
    var r = try startRun()
    r = try insert()
    var box = try XCTUnwrap(r.selViewBox)
    let screen = app.windows.firstMatch.frame
    tap(CGPoint(x: box.midX, y: box.midY))
    r = try readout(where: { $0.menuUp }, "a tap inside brings the menu")
    _ = revealMenuEntry("Copy")
    var menu = menuFrame
    save("menu-middle")
    print("[placement] middle: area \(box), menu \(menu), rows end at \(r.origin.y)")
    XCTAssertTrue(screen.contains(menu), "the menu is on the screen (\(menu) in \(screen))")
    XCTAssertFalse(menu.intersects(box.insetBy(dx: 2, dy: 2)), "never over the area")

    // Move the picture to the top of the notebook's view (just under the rows): the menu cannot go above it inside the view.
    tap(CGPoint(x: box.midX, y: box.midY))   // menu away
    r = try readout(where: { !$0.menuUp }, "the menu went")
    let lift = box.minY - (r.origin.y + 6)
    var f = MultiTouch.Finger(start: CGPoint(x: box.midX, y: box.midY), lift: 0)
    f.move(to: CGPoint(x: box.midX, y: box.midY - lift), over: 0.6)
    f.hold(until: 0.9)
    MultiTouch.perform([f], settle: 1.0)
    r = try readout(where: { $0.drops >= 1 && !$0.selLifted }, "moved to the top")
    box = try XCTUnwrap(r.selViewBox)
    tap(CGPoint(x: box.midX, y: box.midY))
    r = try readout(where: { $0.menuUp }, "the menu again")
    _ = revealMenuEntry("Copy")
    menu = menuFrame
    save("menu-top")
    print("[placement] top: area \(box), menu \(menu), rows end at \(r.origin.y)")
    XCTAssertTrue(screen.contains(menu), "the menu is on the screen (\(menu) in \(screen))")
    XCTAssertFalse(menu.intersects(box.insetBy(dx: 2, dy: 2)), "never over the area, even at the top of the view")
    tapMenuEntry("Duplicate")
    r = try readout(where: { $0.imagesTotal == 2 }, "an entry of the menu works there")
  }

  func testThePhotoStripOpensUnderTheToolRowsImageButtonAndFitsTheScreen() throws {
    _ = try photosRun("1")
    let button = app.revealInToolRow(app.buttons["image-button"])
    button.tap()
    let first = app.buttons["recent-photo"].firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 5), "the strip is there")
    Thread.sleep(forTimeInterval: 0.6)
    save("photo-strip")
    let screen = app.windows.firstMatch.frame
    let photos = app.buttons.matching(identifier: "recent-photo").allElementsBoundByIndex.map { $0.frame }
    let gallery = app.buttons["photo-gallery-button"].frame
    let strip = photos.reduce(gallery) { $0.union($1) }
    print("[placement] photo strip \(strip), image button \(button.frame), screen \(screen)")
    XCTAssertEqual(photos.count, 5)
    XCTAssertTrue(screen.contains(strip), "the whole strip is on the screen (\(strip) in \(screen))")
    XCTAssertGreaterThanOrEqual(strip.minY, button.frame.maxY, "under the button it opens from")
    XCTAssertLessThan(abs(strip.midX - button.frame.midX), screen.width / 2, "next to its button")
  }
}
