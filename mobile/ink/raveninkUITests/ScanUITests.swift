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

  func revealScanButton() -> XCUIElement {
    let button = app.buttons["scan-button"]
    exists(button, "the scan button")
    return app.revealInToolRow(button)
  }

  func scanCovers() -> XCUIElementQuery { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'scan-'")) }

  func testTheScanButtonMakesPagesAfterTheCurrentOneWithOneUndo() throws {
    launch()
    openNewNotebook()
    pill(endsWith: "of 1")
    revealScanButton().tap()
    pill(endsWith: "of 3")     // the generated scanner returns two pages
    XCTAssertTrue(app.buttons["undo-button"].isEnabled)
    app.buttons["undo-button"].tap()
    pill(endsWith: "of 1")
    app.buttons["redo-button"].tap()
    pill(endsWith: "of 3")
  }

  func testEveryScanIsKeptInTheLibrarysScannedPagesSection() throws {
    launch()
    openNewNotebook()
    revealScanButton().tap()
    pill(endsWith: "of 3")
    app.buttons["back-button"].tap()
    exists(app.buttons["section-scans"], "the scanned pages section")
    app.revealInToolRow(app.buttons["section-scans"]).tap()
    exists(scanCovers().firstMatch, "the scans are covers")
    XCTAssertEqual(scanCovers().count, 2, "both pages of the session")
    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/ravenink-shots/scans-section-\(UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "phone").png"))
  }

  func testAKeptScanIsAddedToANewNotebookAndDeletedAfterAsking() throws {
    launch()
    openNewNotebook()
    revealScanButton().tap()
    pill(endsWith: "of 3")
    app.buttons["back-button"].tap()
    app.revealInToolRow(app.buttons["section-scans"]).tap()
    exists(scanCovers().firstMatch, "a scan")
    scanCovers().firstMatch.tap()
    exists(app.buttons["scan-add-to-notebook"], "the scan opens in a sheet")
    app.buttons["scan-add-to-notebook"].tap()
    exists(app.buttons["New notebook"], "add to a new notebook")
    app.buttons["New notebook"].tap()
    exists(app.otherElements["page-pill"], "the new notebook opens")
    pill(endsWith: "of 2")      // its blank page and the scanned one

    // Back to the library: delete the other scan (asks first).
    app.buttons["back-button"].tap()
    app.revealInToolRow(app.buttons["section-scans"]).tap()
    exists(scanCovers().firstMatch, "the scans")
    scanCovers().firstMatch.tap()
    exists(app.buttons["scan-delete"], "delete")
    app.buttons["scan-delete"].tap()
    exists(app.buttons["Delete scan"], "it asks first")
    if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() } else { app.otherElements["PopoverDismissRegion"].firstMatch.tap() }
    XCTAssertTrue(app.buttons["scan-delete"].exists, "cancel keeps it")
    app.buttons["scan-delete"].tap()
    app.buttons["Delete scan"].tap()
    let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 1"), object: scanCovers())
    XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 8), .completed, "one scan left")
  }

  func testAScanToAnOpenNotebookFromTheSheet() throws {
    launch()
    openNewNotebook()
    revealScanButton().tap()
    pill(endsWith: "of 3")
    app.buttons["back-button"].tap()
    app.revealInToolRow(app.buttons["section-scans"]).tap()
    scanCovers().firstMatch.tap()
    exists(app.buttons["scan-add-to-notebook"], "sheet")
    app.buttons["scan-add-to-notebook"].tap()
    exists(app.buttons["Untitled"], "the open notebook is listed")
    app.buttons["Untitled"].tap()
    pill(endsWith: "of 4")      // 3 + the scan
  }

  func testNoCameraMeansNoScanButton() throws {
    launch(fake: "unsupported")
    openNewNotebook()
    XCTAssertTrue(app.buttons["pdf-button"].exists, "the tool row is there")
    XCTAssertFalse(app.buttons["scan-button"].exists, "but no scan button without a camera")
    app.buttons["back-button"].tap()
    app.revealInToolRow(app.buttons["section-scans"]).tap()
    exists(any("scans-empty"), "the section says so")
    XCTAssertFalse(app.buttons["library-scan-button"].exists)
  }

  func testARefusedCameraSaysHowToAllowIt() throws {
    launch(fake: "denied")
    openNewNotebook()
    revealScanButton().tap()
    let alert = app.alerts["Scanning"]
    exists(alert, "the notice")
    XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Camera access is off'")).count > 0, alert.debugDescription)
    alert.buttons["OK"].tap()
    pill(endsWith: "of 1")
  }
}
