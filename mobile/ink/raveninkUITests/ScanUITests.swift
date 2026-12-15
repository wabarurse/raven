import XCTest
import UIKit

/// Page scanning with the generated scanner (`-RAVENINK_FAKE_SCANS`): the tool row's scan button, the pages it makes, the library's scanned-pages section.
final class ScanUITests: XCTestCase {
  var app: XCUIApplication!

  override func setUp() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
  }

  override func tearDown() { XCUIDevice.shared.orientation = .portrait }

  func launch(fake: String = "1") {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_LIBRARY", "1", "-RAVENINK_FRESH", "1", "-RAVENINK_FAKE_SCANS", fake]
    app.launch()
  }

  func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

  func exists(_ e: XCUIElement, _ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(e.waitForExistence(timeout: timeout), what, file: file, line: line)
  }

  func openNewNotebook() {
    exists(app.buttons["new-notebook-button"], "the library")
    app.buttons["new-notebook-button"].tap()
    exists(app.otherElements["page-pill"], "the notebook opens")
  }

  func pill(endsWith text: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) {
    let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label ENDSWITH %@", text), object: app.otherElements["page-pill"])], timeout: timeout)
    XCTAssertEqual(result, .completed, "the pill ends '\(text)', it reads '\(app.otherElements["page-pill"].label)'", file: file, line: line)
  }

  /// The confirmation's "Discard" (the sheet's own button has the same label and the id scan-discard).
  var confirmDiscard: XCUIElement { app.buttons.matching(NSPredicate(format: "label == 'Discard' AND identifier != 'scan-discard'")).firstMatch }

  func scanCovers() -> XCUIElementQuery { app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'scan-cover-'")) }

  func testScanFromTheNewPageMenuMakesPagesAfterTheCurrentOneWithOneUndo() throws {
    launch()
    openNewNotebook()
    pill(endsWith: "of 1")
    app.scanViaMenu()
    pill(endsWith: "of 3")     // the generated scanner returns two pages
    XCTAssertTrue(app.buttons["undo-button"].isEnabled)
    app.buttons["undo-button"].tap()
    pill(endsWith: "of 1")
    app.buttons["redo-button"].tap()
    pill(endsWith: "of 3")
  }

  func testTheLibraryScansThenAsksWhichNotebookAndAScanIsKeptUntilItIsAdded() throws {
    launch()
    openNewNotebook()
    app.buttons["back-button"].tap()
    exists(app.buttons["library-scan-button"], "the library's scan button")
    app.buttons["library-scan-button"].tap()
    exists(any("scan-cover-2"), "the scans are in the inbox sheet, both picked")
    XCTAssertEqual(scanCovers().count, 2)
    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/ravenink-shots/scan-inbox-\(UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "phone").png"))
    // Closing the sheet keeps the scans: the button now has a "waiting" entry.
    app.buttons["scan-inbox-close"].tap()
    exists(app.buttons["library-scan-button"], "back in the library")
    app.buttons["library-scan-button"].tap()
    let waiting = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Scans waiting'")).firstMatch
    exists(waiting, "the scans are still waiting")
    waiting.tap()
    exists(any("scan-cover-1"), "the inbox again, with them")
    // Add both to the existing notebook.
    app.buttons["scan-add-to-notebook"].tap()
    exists(app.buttons["Untitled"], "the notebook is listed")
    app.buttons["Untitled"].tap()
    pill(endsWith: "of 3")      // its page and the two scanned ones
    // They left the inbox.
    app.buttons["back-button"].tap()
    app.buttons["library-scan-button"].tap()    // no waiting entry any more: a plain scan button starts the camera at once
    exists(any("scan-cover-1"), "a new scan session's sheet")
    XCTAssertEqual(scanCovers().count, 2, "only the new two, not the earlier ones")
  }

  func testScansAddedToANewNotebookAndDiscardedAfterAsking() throws {
    launch()
    exists(app.buttons["library-scan-button"], "the library's scan button")
    app.buttons["library-scan-button"].tap()
    exists(any("scan-cover-1"), "the inbox sheet")
    app.buttons["scan-add-to-notebook"].tap()
    exists(app.buttons["New notebook"], "a new notebook is offered")
    app.buttons["New notebook"].tap()
    exists(app.otherElements["page-pill"], "the new notebook opens")
    pill(endsWith: "of 3")      // its blank page and the two scanned ones

    app.buttons["back-button"].tap()
    app.buttons["library-scan-button"].tap()
    exists(any("scan-cover-1"), "another scan session")
    app.buttons["scan-discard"].tap()
    exists(confirmDiscard, "it asks first")
    if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() } else { app.otherElements["PopoverDismissRegion"].firstMatch.tap() }
    XCTAssertTrue(any("scan-cover-1").exists, "cancel keeps them")
    app.buttons["scan-discard"].tap()
    confirmDiscard.tap()
    exists(any("scan-inbox-empty"), "discarded")
  }

  func testNoCameraMeansNoScanEntriesAnywhere() throws {
    launch(fake: "unsupported")
    XCTAssertFalse(app.buttons["library-scan-button"].exists, "no scan button in the library")
    openNewNotebook()
    app.buttons["add-page-button"].press(forDuration: 1.0)
    exists(app.entry("PDF"), "the new-page menu is there")
    XCTAssertFalse(app.entry("Scan").exists, "but no Scan in it")
  }

  func testARefusedCameraSaysHowToAllowIt() throws {
    launch(fake: "denied")
    openNewNotebook()
    app.scanViaMenu()
    let alert = app.alerts["Scanning"]
    exists(alert, "the notice")
    XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Camera access is off'")).count > 0, alert.debugDescription)
    alert.buttons["OK"].tap()
    pill(endsWith: "of 1")
  }
}
