import XCTest

/// Scanned pages, end to end, over the app's generated scanner
/// (`-RAVENH_FAKE_SCANS 1`: two paper pages per scan; `unsupported` = a device
/// without a camera, like the simulator): the library's "scanned pages" place
/// (scan, list, view, delete, survive a relaunch) and the notebook toolbar's
/// "+ scan" (pick from the pool, or scan new and import what was scanned).
/// The server is a closed loopback port; nothing leaves the app.
final class ScanTests: XCTestCase {
  private func launch(scans: String = "1", reset: Bool = true) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_FAKE_SCANS", scans]
      + (reset ? ["-RAVENH_RESET", "1"] : [])
    app.launch()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    return app
  }

  private func thumbs(_ app: XCUIApplication) -> XCUIElementQuery {
    app.buttons.matching(identifier: "scan-thumb")
  }

  private func waitFor(_ format: String, _ args: [Any], _ object: Any, timeout: TimeInterval = 8) {
    expectation(for: NSPredicate(format: format, argumentArray: args), evaluatedWith: object)
    waitForExpectations(timeout: timeout)
  }

  private func openScansSection(_ app: XCUIApplication) {
    app.buttons["scans-section-button"].tap()
    waitFor("label == %@", ["scanned pages"], app.staticTexts["pane-title"])
  }

  private func scanFromLibrary(_ app: XCUIApplication, expectCount: Int) {
    app.buttons["scan-button"].tap()
    waitFor("count == %d", [expectCount], thumbs(app))
  }

  private func openNewNotebook(_ app: XCUIApplication) {
    app.buttons["new-notebook-button"].tap()
    XCTAssertTrue(app.buttons["create-button"].waitForExistence(timeout: 5))
    app.buttons["create-button"].tap()
    XCTAssertTrue(app.buttons["test-ink-button"].waitForExistence(timeout: 10))
  }

  private func confirmDelete(_ app: XCUIApplication) {
    let sheet = app.descendants(matching: .any).matching(identifier: "sheet").firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 3), "deleting a scan asks first")
    sheet.buttons["delete"].tap()
    waitFor("exists == false", [], sheet)
  }

  func testScanFromTheLibrarySectionListsTheScannedPages() throws {
    continueAfterFailure = false
    let app = launch()
    openScansSection(app)
    XCTAssertTrue(app.descendants(matching: .any)["scans-empty"].waitForExistence(timeout: 3), "the empty line shows first")
    XCTAssertEqual(thumbs(app).count, 0)
    scanFromLibrary(app, expectCount: 2)
    XCTAssertFalse(app.descendants(matching: .any)["scans-empty"].exists)
    // A second session lands in front of the first.
    scanFromLibrary(app, expectCount: 4)
  }

  func testTappingAScanShowsItLarger() throws {
    continueAfterFailure = false
    let app = launch()
    openScansSection(app)
    scanFromLibrary(app, expectCount: 2)
    thumbs(app).element(boundBy: 0).tap()
    let viewer = app.descendants(matching: .any)["scan-viewer"]
    XCTAssertTrue(viewer.waitForExistence(timeout: 3))
    XCTAssertTrue(app.buttons["scan-viewer-close"].exists)
    app.buttons["scan-viewer-close"].tap()
    waitFor("exists == false", [], viewer)
    XCTAssertEqual(thumbs(app).count, 2)
  }

  func testDeleteRemovesAScanAndSurvivesARelaunch() throws {
    continueAfterFailure = false
    let app = launch()
    openScansSection(app)
    scanFromLibrary(app, expectCount: 2)
    app.buttons.matching(identifier: "scan-delete").element(boundBy: 0).tap()
    confirmDelete(app)
    waitFor("count == %d", [1], thumbs(app))

    app.terminate()
    let again = launch(reset: false)
    openScansSection(again)
    waitFor("count == %d", [1], thumbs(again))
    again.buttons["scan-delete"].tap()
    confirmDelete(again)
    waitFor("count == %d", [0], thumbs(again))
    XCTAssertTrue(again.descendants(matching: .any)["scans-empty"].waitForExistence(timeout: 3))
  }

  func testWithoutACameraTheScanButtonSaysSoInsteadOfFailing() throws {
    continueAfterFailure = false
    let app = launch(scans: "unsupported")
    openScansSection(app)
    app.buttons["scan-button"].tap()
    let notice = app.descendants(matching: .any)["scan-notice"]
    XCTAssertTrue(notice.waitForExistence(timeout: 3))
    XCTAssertTrue(notice.label.contains("no camera"), notice.label)
    XCTAssertEqual(thumbs(app).count, 0)
  }

  func testImportFromTheNotebookToolbarAddsAPageAndKeepsTheScan() throws {
    continueAfterFailure = false
    let app = launch()
    openScansSection(app)
    scanFromLibrary(app, expectCount: 2)
    app.buttons["files"].tap()
    openNewNotebook(app)
    let pages = app.buttons["pages-button"]
    XCTAssertEqual(pages.value as? String, "page 1 of 1")

    app.buttons["import-scan-button"].revealInToolbarAndTap(app)
    let picks = app.buttons.matching(identifier: "scan-pick")
    XCTAssertTrue(picks.firstMatch.waitForExistence(timeout: 3))
    XCTAssertEqual(picks.count, 2)
    let importButton = app.buttons["import-scans-button"]
    XCTAssertFalse(importButton.isEnabled, "nothing selected yet")
    picks.element(boundBy: 0).tap()
    XCTAssertTrue((picks.element(boundBy: 0).value as? String ?? "").hasPrefix("selected"))
    XCTAssertEqual(importButton.label, "add 1 page")
    importButton.tap()
    waitFor("value == %@", ["page 2 of 2"], pages)
    XCTAssertFalse(app.descendants(matching: .any)["sheet"].exists, "the sheet closes")

    // The scan stays in the pool.
    app.buttons["back-button"].tap()
    openScansSection(app)
    waitFor("count == %d", [2], thumbs(app))
  }

  func testScanNewInTheSheetSelectsWhatWasScannedAndImportsIt() throws {
    continueAfterFailure = false
    let app = launch()
    openNewNotebook(app)
    let pages = app.buttons["pages-button"]
    app.buttons["import-scan-button"].revealInToolbarAndTap(app)
    XCTAssertTrue(app.descendants(matching: .any)["scans-empty"].waitForExistence(timeout: 3))
    app.buttons["scan-new-button"].tap()
    let picks = app.buttons.matching(identifier: "scan-pick")
    waitFor("count == %d", [2], picks)
    for index in 0..<2 {
      XCTAssertTrue((picks.element(boundBy: index).value as? String ?? "").hasPrefix("selected"), "scan \(index + 1) is selected")
    }
    let importButton = app.buttons["import-scans-button"]
    XCTAssertEqual(importButton.label, "add 2 pages")
    importButton.tap()
    waitFor("value == %@", ["page 2 of 3"], pages)
  }

  func testUnsupportedScannerInTheSheetSaysSo() throws {
    continueAfterFailure = false
    let app = launch(scans: "unsupported")
    openNewNotebook(app)
    app.buttons["import-scan-button"].revealInToolbarAndTap(app)
    app.buttons["scan-new-button"].tap()
    let notice = app.descendants(matching: .any)["scan-notice"]
    XCTAssertTrue(notice.waitForExistence(timeout: 3))
    XCTAssertTrue(notice.label.contains("no camera"), notice.label)
  }
}
