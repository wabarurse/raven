import XCTest
import UIKit

/// "New page > Image": the picture is the page (its background, like a PDF or scanned page), not a picture on a blank page.
final class ImagePageUITests: InkTestCase {
  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  func number(_ r: Readout, _ key: String) -> Double { r.raw.split(separator: " ").first { $0.hasPrefix(key + "=") }.flatMap { Double($0.dropFirst(key.count + 1)) } ?? 0 }

  private func shot(_ name: String) {
    let suffix = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "phone"
    try? FileManager.default.createDirectory(atPath: "/tmp/ravenink-shots", withIntermediateDirectories: true)
    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/ravenink-shots/\(name)-\(suffix).png"))
  }

  /// A recent photo of the strip (opened by the menu's Image, in its page mode) becomes a page: a PDF-kind page, no picture object, no selection, one undo.
  func testARecentPhotoBecomesAPageThatIsTheBackgroundAndUndoTakesItOut() throws {
    let before = try launch(pages: 2, extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_FAKE_PHOTOS", "1"])
    XCTAssertEqual(before.pages, 2)
    app.newPageChoice("Image")
    XCTAssertTrue(app.descendants(matching: .any)["photo-strip-page-mode"].waitForExistence(timeout: 5), "the strip opens in its page mode")
    let photo = app.buttons["recent-photo"].firstMatch
    XCTAssertTrue(photo.waitForExistence(timeout: 5))
    photo.tap()
    let r = try readout(where: { $0.pages == 3 && self.number($0, "pdfPagesImported") >= 1 && self.number($0, "pdfTextures") >= 1 && $0.phase == "idle" }, "the photo is a page, drawn", timeout: 25)
    XCTAssertEqual(r.imagesTotal, 0, "no picture object: the picture is the page")
    XCTAssertEqual(r.selImages, 0)
    XCTAssertEqual(r.images, 0)
    XCTAssertEqual(r.undo, 1, "one undo step")
    XCTAssertFalse(app.descendants(matching: .any)["photo-strip"].exists, "the strip closed")
    shot("image-page")
    app.buttons["undo-button"].tap()
    _ = try readout(where: { $0.pages == 2 }, "one undo removes the page")
  }

  /// The gallery of the strip's page mode: a generated picture (a test run has no picker) makes a page of the picture's proportion, 612 wide.
  func testTheGalleryPathMakesAPageOfThePicturesProportion() throws {
    _ = try launch(pages: 1, extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TEST_IMAGE", "1200x800"])
    app.newPageChoice("Image")
    let r = try readout(where: { $0.pages == 2 && self.number($0, "pdfPagesImported") >= 1 && $0.phase == "idle" }, "the picture is a page", timeout: 25)
    XCTAssertEqual(r.imagesTotal, 0)
    XCTAssertEqual(r.selImages, 0)
    // Page 1 is Letter (612 x 792); the picture's page is 612 wide and 408 tall (3:2): the notebook is as wide as before and 408 taller plus the gap.
    XCTAssertEqual(r.content.width, 612, accuracy: 1, "fit to the notebook's page width")
    XCTAssertEqual(r.content.height, 792 + 408 + 2 * 20 + 18, accuracy: 40, "the page is as tall as the picture's proportion asks: \(r.content)")
  }

  /// Old behaviour is gone: the image tool still puts a picture ON a page (a movable object) and the menu's Image does not.
  func testTheImageToolStillPutsAnObjectOnThePage() throws {
    _ = try launch(pages: 1, extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TEST_IMAGE", "1200x800"])
    app.buttons["image-button"].tap()
    let r = try readout(where: { $0.imagesTotal == 1 && $0.pages == 1 }, "a picture object on the page", timeout: 25)
    XCTAssertEqual(r.pages, 1, "no new page")
  }

  /// Page mode and picture mode never get mixed up: the menu's Image opens the strip in page mode; another tool closes it; the image button then opens it in
  /// picture mode, and a photo tapped there is a picture ON the page (an object), not a page.
  func testAfterThePageModeAnotherToolAndTheImageButtonGivePictureMode() throws {
    _ = try launch(pages: 2, extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_FAKE_PHOTOS", "1"])
    app.newPageChoice("Image")
    XCTAssertTrue(app.descendants(matching: .any)["photo-strip-page-mode"].waitForExistence(timeout: 5))
    app.buttons["lasso-button"].tap()
    XCTAssertFalse(app.buttons["recent-photo"].firstMatch.waitForExistence(timeout: 1.5), "another tool closes the strip")
    app.buttons["image-button"].tap()
    XCTAssertTrue(app.buttons["recent-photo"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(app.descendants(matching: .any)["photo-strip-page-mode"].exists, "the image button opens picture mode")
    app.buttons["recent-photo"].firstMatch.tap()
    let r = try readout(where: { $0.imagesTotal == 1 && $0.imgPending == 0 }, "a picture on the page", timeout: 20)
    XCTAssertEqual(r.pages, 2, "no page was made")
  }
}

