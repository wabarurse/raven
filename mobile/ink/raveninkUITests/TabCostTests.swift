import XCTest
import UIKit

/// What a tab switch costs with big notebooks, and the app's memory with four tabs open (three notebooks of 5 pages x 3000 strokes, one of a
/// 50-page PDF). Only the front tab's notebook is alive: a switch saves the one in front (`closeMs`), opens the other's package and draws its
/// first frame (`openMs`, from the tap's reconcile to that frame). The numbers are printed (`[tab cost]`) for the review; the bars are loose
/// (a simulator under load), they catch an order-of-magnitude regression, not a frame.
final class TabCostTests: XCTestCase {
  var app: XCUIApplication!

  override func setUp() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
  }

  override func tearDown() { XCUIDevice.shared.orientation = .portrait }

  private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

  private func readout() -> [String: String] {
    let label = app.staticTexts["ink-readout"].label
    var out: [String: String] = [:]
    for pair in label.split(separator: " ") {
      let kv = pair.split(separator: "=", maxSplits: 1)
      if kv.count == 2 { out[String(kv[0])] = String(kv[1]) }
    }
    return out
  }

  /// Waits for the front notebook's first frame (its `openMs`), and returns the readout then.
  private func waitForOpen(_ what: String, timeout: TimeInterval = 30) -> [String: String] {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
      let r = readout()
      if let open = r["openMs"], open != "none" { return r }
      Thread.sleep(forTimeInterval: 0.1)
    }
    XCTFail("\(what): no first frame — \(app.staticTexts["ink-readout"].label)")
    return [:]
  }

  private func waitForSaved(_ what: String, timeout: TimeInterval = 60) {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
      if readout()["unsaved"] == "0", (Int(readout()["saves"] ?? "0") ?? 0) > 0 { return }
      Thread.sleep(forTimeInterval: 0.2)
    }
    XCTFail("\(what): not saved — \(app.staticTexts["ink-readout"].label)")
  }

  private func newNotebook() {
    let plus = app.buttons["new-notebook-button"]
    XCTAssertTrue(plus.waitForExistence(timeout: 8))
    plus.tap()
    XCTAssertTrue(app.otherElements["page-pill"].waitForExistence(timeout: 8))
  }

  /// More → Debug → ink → "fill with 3000 strokes each".
  private func fillEveryPage() {
    any("more-menu").tap()
    // (SwiftUI formats the number for the locale: "3,000".)
    for title in ["Debug", "ink", "fill with 3?000 strokes each"] {
      let item = app.buttons.matching(NSPredicate(format: "label LIKE %@", title)).firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 5), "menu entry \(title): \(app.debugDescription)")
      item.tap()
    }
  }

  private func tabs() -> XCUIElementQuery {
    app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-' AND NOT (identifier BEGINSWITH 'tab-close-')"))
  }

  /// Four tabs on a phone are 100 points wide each: a tap on a tab's title opens it (it was given to the x beside it and closed the tab).
  func testATapOnATabBringsItsNotebookToTheFront() {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_LIBRARY", "1", "-RAVENINK_FRESH", "1"]
    app.launch()
    newNotebook()
    app.buttons["add-page-button"].tap()
    for _ in 0..<3 { app.buttons["back-button"].tap(); newNotebook() }
    XCTAssertEqual(app.otherElements["page-pill"].label, "page 1 of 1")
    XCTAssertEqual(tabs().count, 4)
    // The middle of the first tab: on a phone that is 12 points right of its x (the title), and it must open the tab, not close it.
    tabs().element(boundBy: 0).tap()
    Thread.sleep(forTimeInterval: 1)
    XCTAssertEqual(tabs().count, 4, "a tap on a tab never closes it")
    XCTAssertEqual(app.otherElements["page-pill"].label, "page 1 of 2", "the first notebook (2 pages) is in front")
  }

  func testFourTabsOfBigNotebooksAndAPDFSwitchCostAndMemory() {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_LIBRARY", "1", "-RAVENINK_FRESH", "1", "-RAVENINK_TEST_PDF", "50"]
    app.launch()

    // Three notebooks of 5 pages x 3000 strokes (15 000 strokes each).
    var emptyMem = 0
    for n in 1...3 {
      if n > 1 { app.buttons["back-button"].tap() }
      newNotebook()
      if n == 1 { emptyMem = Int(readout()["memMB"] ?? "") ?? 0 }
      for _ in 0..<4 { app.buttons["add-page-button"].tap() }
      fillEveryPage()
      waitForSaved("notebook \(n) filled")
    }
    // A fourth of 50 PDF pages (the pdf button imports the generated PDF in a test run).
    app.buttons["back-button"].tap()
    newNotebook()
    app.revealInToolRow(app.buttons["pdf-button"]).tap()
    let pdfEnd = Date().addingTimeInterval(30)
    while Date() < pdfEnd, readout()["pdfPagesImported"] != "50" { Thread.sleep(forTimeInterval: 0.2) }
    XCTAssertEqual(readout()["pdfPagesImported"], "50")
    waitForSaved("the PDF notebook")
    // Fling through it so the PDF cache fills.
    for _ in 0..<6 { app.swipeUp(velocity: .fast); Thread.sleep(forTimeInterval: 0.3) }
    Thread.sleep(forTimeInterval: 1.5)
    let pdfMem = Int(readout()["memMB"] ?? "") ?? 0
    XCTAssertEqual(tabs().count, 4, "four tabs")

    // Switch round the tabs twice: each switch saves the front notebook and opens the other.
    var lines: [String] = []
    var opens: [Double] = [], mems: [Int] = [], alive: [Int] = []
    // A finger draws: before each switch a short line goes on the page in view, so the switch saves a page of
    // 3000 strokes (`closeMs`) as it would after writing.
    // (A test run with -RAVENINK_FRESH starts each notebook it opens with fresh settings: the switch is flipped on each.)
    let window = app.windows.firstMatch.frame
    for round in 0..<2 {
      for index in 0..<4 {
        if readout()["pencilOnly"] == "1" { app.revealInToolRow(app.buttons["pencil-only-toggle"]).tap() }
        let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.width * 0.35, dy: window.height * 0.6))
        from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: 80, dy: 30)), withVelocity: 300, thenHoldForDuration: 0.1)
        Thread.sleep(forTimeInterval: 0.3)
        let before = readout()
        let tab = tabs().element(boundBy: index)
        tab.tap()
        let r = waitForOpen("round \(round) tab \(index)")
        Thread.sleep(forTimeInterval: 1.0)   // the idle prefetch and the PDF rasters land
        let settled = readout()
        let open = Double(r["openMs"] ?? "") ?? -1
        let mem = Int(settled["memMB"] ?? "") ?? -1
        opens.append(open)
        alive.append(Int(settled["controllers"] ?? "") ?? -1)
        mems.append(mem)
        lines.append("round \(round) tab \(index + 1)\(index == 3 ? " (pdf)" : ""): open \(r["openMs"] ?? "?") ms (close of the previous, its line saved: \(r["closeMs"] ?? "?") ms), memory \(mem) MB, undo before the switch \(before["undo"] ?? "?") unsaved \(before["unsaved"] ?? "?"), strokes in memory \(settled["strokes"] ?? "?"), segments drawn \(settled["drawn"] ?? "?"), PDF textures \(settled["pdfTextures"] ?? "-") (\((Int(settled["pdfBytes"] ?? "") ?? 0) / 1_048_576) MB)")
      }
    }
    Thread.sleep(forTimeInterval: 5)
    let later = readout()["controllers"] ?? "?"
    let summary = "[tab cost] alive 5 s after the last switch: \(later)\n[tab cost] \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"): one empty notebook \(emptyMem) MB, after the PDF fling \(pdfMem) MB\n"
      + lines.joined(separator: "\n")
      + "\n[tab cost] open max \(opens.max() ?? 0) ms, median \(opens.sorted()[opens.count / 2]) ms; memory max \(mems.max() ?? 0) MB; notebook screens alive after each switch \(alive.map(String.init).joined(separator: ","))"
    print(summary)
    let attachment = XCTAttachment(string: summary)
    attachment.name = "tab-cost"
    attachment.lifetime = .keepAlways
    add(attachment)
    try? summary.write(toFile: "/tmp/ravenink-tab-cost-\(UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone").txt", atomically: true, encoding: .utf8)
    XCTAssertLessThanOrEqual(alive.max() ?? 0, 2, "the front tab's notebook, and at most the one SwiftUI still holds from the last switch")
    XCTAssertLessThan(opens.max() ?? 0, 3000, "a tab switch under 3 s even on a loaded simulator")
    XCTAssertLessThan(mems.max() ?? 0, 1500, "four tabs stay far from an iPhone's limit (only the front notebook is alive)")
  }
}
