import XCTest
import UIKit

/// The library's Goodnotes import of several files at once. The system file picker cannot be driven from a test, so `-RAVENINK_IMPORT_GOODNOTES` hands the app the same
/// list the picker would (paths separated by "|") and everything after that is the real path: the batch, the progress, the result. The files are small synthetic ones
/// (`GoodnotesFixtures/`, written by GoodnotesImportTests.UITestFixtures), nothing of the owner's.
final class GoodnotesImportUITests: XCTestCase {
  var app: XCUIApplication!

  static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("GoodnotesFixtures")

  func path(_ name: String) -> String { Self.folder.appendingPathComponent(name).path }

  override func setUp() { continueAfterFailure = false }

  func launch(_ files: [String], delay: Double) {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_LIBRARY", "1", "-RAVENINK_FRESH", "1", "-RAVENINK_IMPORT_DELAY", "\(delay)", "-RAVENINK_IMPORT_GOODNOTES", files.map(path).joined(separator: "|")]
    app.launch()
  }

  func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

  func snap(_ name: String) {
    let shot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: shot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    let directory = URL(fileURLWithPath: "/tmp/ravenink-shots")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? shot.pngRepresentation.write(to: directory.appendingPathComponent(name + (UIDevice.current.userInterfaceIdiom == .pad ? "-ipad" : "-phone") + ".png"))
  }

  func testSeveralFilesImportOneAfterAnotherWithOneProgressAndOneSummary() {
    // alpha, beta, a duplicate of alpha under another file name, a file that is not Goodnotes, and one with a record ravenink cannot read.
    launch(["alpha.goodnotes", "beta.goodnotes", "alpha copy.goodnotes", "broken.goodnotes", "gamma.goodnotes"], delay: 1.5)
    let progress = any("goodnotes-progress-text")
    XCTAssertTrue(progress.waitForExistence(timeout: 10), "one progress view")
    XCTAssertTrue(progress.label.contains(" of 5: "), progress.label)
    snap("multi-import-progress")
    XCTAssertTrue(any("goodnotes-result").waitForExistence(timeout: 40), "one summary at the end")
    XCTAssertEqual(any("goodnotes-result-title").label, "3 of 5 imported, 1 already in library, 1 failed")
    XCTAssertTrue(any("goodnotes-result-row-alpha copy").label.contains("already in library"), any("goodnotes-result-row-alpha copy").label)
    XCTAssertTrue(any("goodnotes-result-row-broken").label.contains("failed"), any("goodnotes-result-row-broken").label)
    XCTAssertTrue(any("goodnotes-result-row-gamma").label.contains("1 record not imported"), any("goodnotes-result-row-gamma").label)
    XCTAssertTrue(any("goodnotes-result-row-alpha").label.contains("2 pages, 8 strokes"), any("goodnotes-result-row-alpha").label)
    snap("multi-import-summary")
    // A finished notebook opens from its row.
    any("goodnotes-result-row-beta").tap()
    XCTAssertTrue(app.otherElements["page-pill"].waitForExistence(timeout: 10), "the notebook opens")
    XCTAssertTrue(app.otherElements["page-pill"].label.contains("of 2"), app.otherElements["page-pill"].label)
  }

  func testCancelStopsAfterTheCurrentFileAndKeepsTheFinishedOnes() {
    launch(["alpha.goodnotes", "beta.goodnotes", "gamma.goodnotes", "alpha copy.goodnotes"], delay: 6)
    XCTAssertTrue(any("goodnotes-progress-text").waitForExistence(timeout: 10))
    app.buttons["goodnotes-import-cancel"].tap()
    snap("multi-import-cancelling")
    XCTAssertTrue(any("goodnotes-result").waitForExistence(timeout: 30))
    // The first file was in hand (6 s per file, the tap comes within one): it finished; the others were not started.
    XCTAssertEqual(any("goodnotes-result-title").label, "1 of 4 imported, 3 cancelled")
    XCTAssertTrue(any("goodnotes-result-row-alpha").label.contains("2 pages"), any("goodnotes-result-row-alpha").label)
    app.buttons["goodnotes-result-done"].tap()
    XCTAssertTrue(app.buttons["notebook-Batch alpha"].waitForExistence(timeout: 5), "the finished notebook is in the library")
    XCTAssertFalse(app.buttons["notebook-Batch beta"].exists, "a cancelled file was not imported")
  }

  func testOneFileKeepsTheOldFlow() {
    launch(["beta.goodnotes"], delay: 0)
    XCTAssertTrue(any("goodnotes-result").waitForExistence(timeout: 20))
    XCTAssertEqual(any("goodnotes-result-title").label, "Imported “beta”")
    app.buttons["goodnotes-result-open"].tap()
    XCTAssertTrue(app.otherElements["page-pill"].waitForExistence(timeout: 10), "Open opens the notebook")
  }
}
