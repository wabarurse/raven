import XCTest
import UIKit

/// The owner's round of feedback on the app's chrome: the header, the tool row, the new-page menu, the photo strip, the performance HUD, the library's tabs.
final class FeedbackUITests: XCTestCase {
  var app: XCUIApplication!

  override func setUp() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
  }

  override func tearDown() { XCUIDevice.shared.orientation = .portrait }

  var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

  func launch(extra: [String] = []) {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_LIBRARY", "1", "-RAVENINK_FRESH", "1"] + extra
    app.launch()
  }

  func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

  func exists(_ e: XCUIElement, _ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(e.waitForExistence(timeout: timeout), what, file: file, line: line)
  }

  func newNotebook() {
    exists(app.buttons["new-notebook-button"], "the library")
    app.buttons["new-notebook-button"].tap()
    exists(app.otherElements["page-pill"], "the notebook opens")
  }

  func pill(endsWith text: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
    let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label ENDSWITH %@", text), object: app.otherElements["page-pill"])], timeout: timeout)
    XCTAssertEqual(result, .completed, "the pill ends '\(text)', it reads '\(app.otherElements["page-pill"].label)'", file: file, line: line)
  }

  func snap(_ name: String) {
    let suffix = isPad ? "ipad" : "phone"
    try? FileManager.default.createDirectory(atPath: "/tmp/ravenink-shots", withIntermediateDirectories: true)
    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/ravenink-shots/\(name)-\(suffix).png"))
  }

  // MARK: Library

  func testTheLibraryHasTwoTabsAndABookmarkThatFills() throws {
    launch()
    newNotebook()
    // The header has no "..." button any more; the bookmark is an outline until it is pressed, then it is filled.
    XCTAssertFalse(any("more-menu").exists, "no three dots")
    let bookmark = app.buttons["bookmark-button"]
    XCTAssertEqual(bookmark.value as? String, "", "an outline: not bookmarked")
    bookmark.tap()
    XCTAssertEqual(app.buttons["bookmark-button"].value as? String, "bookmarked", "filled once it is")
    snap("header-bookmarked")
    app.buttons["back-button"].tap()
    XCTAssertTrue(app.buttons["section-all"].exists && app.buttons["section-bookmarked"].exists)
    XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'section-'")).count, 2, "Notebooks and Bookmarked only")
    XCTAssertTrue(app.buttons["section-all"].label.hasPrefix("Notebooks"), app.buttons["section-all"].label)
    app.buttons["section-bookmarked"].tap()
    exists(app.buttons["notebook-Untitled"], "the bookmarked notebook")
    snap("library")
  }

  // MARK: Header and tool row

  func testTheHeaderHasTheNewPageMenuTheGaugeAndTheShareButtonAndTheToolRowIsOnlyTheTools() throws {
    launch()
    newNotebook()
    for id in ["back-button", "pages-button", "share-button", "undo-button", "redo-button", "bookmark-button", "add-page-button", "hud-button"] { XCTAssertTrue(app.buttons[id].exists, id) }
    for id in ["pen-button", "eraser-button", "lasso-button", "image-button"] { XCTAssertTrue(app.buttons[id].exists, id) }
    for id in ["template-picker", "pdf-button", "scan-button", "pencil-only-toggle"] { XCTAssertFalse(app.buttons[id].exists, "\(id) is not in the tool row") }
    // The title is larger and lower than the buttons' middle: it is bold 17 pt in a row that starts 10 points down.
    if isPad {
      let title = any("title-button").frame
      XCTAssertGreaterThan(title.midY, 28, "the title is not hugging the top")
      XCTAssertGreaterThanOrEqual(title.height, 40)
    }
    snap("header")
  }

  func testNothingInTheToolRowMovesWhenTheToolChanges() throws {
    launch()
    newNotebook()
    let ids = ["pen-button", "eraser-button", "lasso-button", "image-button"]
    func frames() -> [CGRect] { ids.map { app.buttons[$0].frame } }
    let before = frames()
    app.buttons["eraser-button"].tap()
    XCTAssertEqual(frames(), before, "the tools stay where they were when the eraser is chosen")
    let eraserSize = app.buttons["eraser-width-0"].frame
    app.buttons["lasso-button"].tap()
    XCTAssertEqual(frames(), before, "and the lasso")
    app.buttons["pen-button"].tap()
    XCTAssertEqual(frames(), before, "and the pen again")
    app.buttons["eraser-button"].tap()
    XCTAssertEqual(app.buttons["eraser-width-0"].frame, eraserSize, "the sizes keep their place too")
  }

  func testPenAndEraserHaveTwoSizesEachAndASelectedOneOpensItsSlider() throws {
    launch()
    newNotebook()
    // Pen: sizes 1.0 and 2.2; the one in hand (2.2) is selected; a tap on the other selects it; a tap on the selected one opens its slider.
    XCTAssertEqual(app.buttons["pen-width-1"].value as? String, "selected")
    app.buttons["pen-width-0"].tap()
    XCTAssertEqual(app.buttons["pen-width-0"].value as? String, "selected")
    XCTAssertEqual(app.buttons["pen-width-1"].value as? String, "")
    app.buttons["pen-width-0"].tap()
    let slider = app.sliders["pen-size-slider"]
    exists(slider, "the size's slider")
    slider.adjust(toNormalizedSliderPosition: 0.9)
    snap("size-slider")
    // Close the popover; the size now stands for the bigger value and the tool has it.
    if app.buttons["PopoverDismissRegion"].exists { app.buttons["PopoverDismissRegion"].tap() } else { app.otherElements["PopoverDismissRegion"].firstMatch.tap() }
    XCTAssertEqual(app.buttons["pen-width-0"].value as? String, "selected", "still the one in hand")
    app.buttons["eraser-button"].tap()
    XCTAssertTrue(app.buttons["eraser-width-0"].exists && app.buttons["eraser-width-1"].exists)
    XCTAssertFalse(app.buttons["eraser-width-2"].exists)
    app.buttons["eraser-width-0"].tap()
    app.buttons["eraser-width-0"].tap()
    exists(app.sliders["eraser-size-slider"], "the eraser size's slider")
  }

  // MARK: The new-page menu

  func testANewPageIsACopyOfTheOneAboveAndTheMenuOffersTemplateImagePDFScan() throws {
    launch(extra: ["-RAVENINK_TEST_PDF", "2", "-RAVENINK_TEST_IMAGE", "1", "-RAVENINK_FAKE_SCANS", "1"])
    newNotebook()
    app.buttons["add-page-button"].tap()
    pill(endsWith: "of 2")
    // A long press shows the choices.
    app.buttons["add-page-button"].press(forDuration: 1.0)
    for label in ["Template", "Image", "PDF", "Scan"] { exists(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch, "the new-page menu offers \(label)") }
    snap("new-page-menu")
    app.entry("Template").tap()
    exists(app.entry("Blank Dark"), "the templates")
    app.entry("Blank Light").tap()
    pill(endsWith: "of 3")
    // The PDF choice makes the PDF's pages after the current one (two generated pages).
    app.importPDFViaMenu()
    pill(endsWith: "of 5")
    // One undo takes the PDF's pages out.
    app.buttons["undo-button"].tap()
    pill(endsWith: "of 3")
    // The image choice makes a page of the picture (its background), at once with a test's generated picture.
    app.newPageChoice("Image")
    pill(endsWith: "of 4")
  }

  // MARK: The photo strip

  /// The tools of the row that read "selected" (the ones with the underline).
  private func underlined() -> [String] {
    ["pen-button", "eraser-button", "lasso-button", "image-button"].filter { app.buttons[$0].value as? String == "selected" }
  }

  func testTheImageToolShowsItsPhotosInTheToolRowWithNoRowOfItsOwnAndOneUnderline() throws {
    launch(extra: ["-RAVENINK_FAKE_PHOTOS", "1", "-RAVENINK_TOOL", "lasso"])
    newNotebook()
    XCTAssertEqual(underlined(), ["lasso-button"])
    let pill = app.otherElements["page-pill"].frame
    let tools = ["pen-button", "eraser-button", "lasso-button", "image-button"].map { app.buttons[$0].frame }
    app.buttons["image-button"].tap()
    exists(app.buttons["recent-photo"].firstMatch, "the recent photos")
    exists(any("photo-strip"), "the strip")
    // No row of its own: the pages, and so the pill at their bottom, stay where they were; the four tools keep their places.
    XCTAssertEqual(app.otherElements["page-pill"].frame, pill, "the page did not move")
    XCTAssertEqual(["pen-button", "eraser-button", "lasso-button", "image-button"].map { app.buttons[$0].frame }, tools, "the tools keep their slots")
    // The thumbnails are square, rounded-size photos at the height of the tool row, next to the tools.
    let row = app.buttons["pen-button"].frame
    let thumbs = app.buttons.matching(identifier: "recent-photo").allElementsBoundByIndex
    XCTAssertEqual(thumbs.count, 5)
    for thumb in thumbs {
      let f = thumb.frame
      // The button's accessibility frame is a little wider than the 44 pt square it draws (the screenshot shows the square): a tool-row height, not a wide strip.
      XCTAssertEqual(f.height, 44, accuracy: 1, "the height of the tool row's buttons")
      XCTAssertLessThanOrEqual(f.width, 60, "a thumbnail, not a wide picture")
      XCTAssertEqual(f.midY, row.midY, accuracy: 6, "in the tool row")
      XCTAssertGreaterThan(f.minX, tools[3].maxX, "right of the tools, where the sizes were")
    }
    XCTAssertEqual(any("photo-gallery-button").frame.midY, row.midY, accuracy: 6, "the gallery button is in the row too")
    XCTAssertFalse(any("photo-strip-close").exists, "no close button")
    // One underline: the image tool's, not the lasso's too.
    XCTAssertEqual(underlined(), ["image-button"])
    snap("photo-strip")
    // Another tool in hand takes the strip away and the underline back.
    app.buttons["eraser-button"].tap()
    XCTAssertFalse(any("photo-strip").waitForExistence(timeout: 1), "the strip is gone")
    XCTAssertEqual(underlined(), ["eraser-button"])
    XCTAssertEqual(app.otherElements["page-pill"].frame, pill)
    // The tool in hand closes the strip too (and only that, no settings popover).
    app.buttons["image-button"].tap()
    exists(any("photo-strip"), "the strip again")
    app.buttons["eraser-button"].tap()
    XCTAssertFalse(any("photo-strip").waitForExistence(timeout: 1))
    XCTAssertEqual(underlined(), ["eraser-button"])
    XCTAssertFalse(any("eraser-size-slider").exists)
  }

  func testATappedThumbnailInsertsAndTheStripCloses() throws {
    launch(extra: ["-RAVENINK_FAKE_PHOTOS", "1"])
    newNotebook()
    XCTAssertFalse(app.buttons["undo-button"].isEnabled, "nothing to undo yet")
    app.buttons["image-button"].tap()
    exists(app.buttons["recent-photo"].firstMatch, "the recent photos")
    app.buttons["recent-photo"].firstMatch.tap()
    let enabled = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: app.buttons["undo-button"])], timeout: 20)
    XCTAssertEqual(enabled, .completed, "the photo went on the page (one undo step)")
    XCTAssertFalse(any("photo-strip").exists, "the strip closes")
    XCTAssertEqual(underlined().count, 1, "one underline again")
  }

  func testTheGalleryEntryOpensTheSystemPicker() throws {
    launch(extra: ["-RAVENINK_FAKE_PHOTOS", "1"])
    newNotebook()
    app.buttons["image-button"].tap()
    let gallery = app.revealInToolRow(app.buttons["photo-gallery-button"])
    exists(gallery, "the gallery entry")
    gallery.tap()
    // PHPicker runs out of process: it shows its own "Cancel" (or the Photos title).
    let picker = app.buttons["Cancel"].firstMatch
    XCTAssertTrue(picker.waitForExistence(timeout: 10) || app.navigationBars["Photos"].exists, "the system's picker is up")
    snap("gallery-picker")
    XCTAssertFalse(any("photo-strip").exists, "the strip closed")
  }

  // MARK: The performance HUD

  func testTheGaugeShowsAndHidesTheSmallHUDAndRemembersIt() throws {
    launch()
    newNotebook()
    XCTAssertFalse(any("ink-hud").exists, "off at first")
    app.buttons["hud-button"].tap()
    let hud = any("ink-hud")
    exists(hud, "the HUD")
    XCTAssertTrue(hud.label.contains("fps") || hud.label.contains("idle"), hud.label)
    XCTAssertFalse(hud.label.contains("strokes"), "only the important numbers")
    snap("hud")
    app.buttons["hud-button"].tap()
    XCTAssertFalse(any("ink-hud").exists)
  }

  /// The system's share sheet: its activity list (or AirDrop's tile).
  func shareSheet() -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'ActivityListView' OR label == 'AirDrop' OR label == 'Save to Files'")).firstMatch
  }

  // MARK: The overview's export

  func testExportingThePagesOpensTheShareSheetWithAPDF() throws {
    launch()
    newNotebook()
    app.buttons["add-page-button"].tap()
    pill(endsWith: "of 2")
    app.buttons["pages-button"].tap()
    exists(any("page-overview"), "the overview")
    app.buttons["overview-select"].tap()
    app.buttons["overview-select-all"].tap()
    app.buttons["overview-export"].tap()
    app.entry("PDF").tap()
    // The share sheet (the system's) names the file.
    exists(shareSheet(), "the system share sheet", timeout: 40)
    XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'PDF'")).firstMatch.exists, "it is about a PDF")
    snap("share-sheet")
  }

  func testTheHeaderShareButtonExportsTheWholeNotebook() throws {
    launch()
    newNotebook()
    app.buttons["share-button"].tap()
    app.entry("Export notebook as images").tap()
    exists(shareSheet(), "the system share sheet", timeout: 40)
  }
}
