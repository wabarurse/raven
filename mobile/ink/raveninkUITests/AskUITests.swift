import XCTest
import UIKit

/// "Ask", end to end against the fake orca (`scripts/fake-orca.ts`, started by `scripts/test-ask-ui.sh` on 127.0.0.1:8917 and nowhere else): lasso a
/// part of a page, Ask, type a question, and watch the drawing arrive as a draft, then Keep (and undo), Clear, close the bar while it runs, a dropped
/// connection, an error and Ask again, a follow-up, and Ask with no address. The fake picks its script from the question
/// (`[drop] why?`). What is proved here is what the screens add to the engine's own tests (the client, the draft and the playback are tested on the Mac):
/// the menu entry, the bar, the mark, the draft over the page and the decisions. Each run takes the simulator's screenshots into
/// `ASK_SHOTS_DIR` when it is set (`TEST_RUNNER_ASK_SHOTS_DIR`).
final class AskUITests: InkTestCase {
  static let fake = ProcessInfo.processInfo.environment["RAVEN_ASK_FAKE_URL"] ?? "http://127.0.0.1:8917"
  static let shots = ProcessInfo.processInfo.environment["ASK_SHOTS_DIR"].flatMap { $0.isEmpty ? nil : $0 }
  static func filled(_ strokes: Int) -> [String] { ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso", "-RAVENINK_STROKES", "\(strokes)"] }

  /// The readout before anything was asked (`strokes` counts what the last frame drew: the draft's ink too while it is up).
  private var baseline: Readout!

  // MARK: Helpers

  private func stage(_ r: Readout) -> String { token(r, "ask") }
  private func drawn(_ r: Readout) -> Int { Int(token(r, "askStrokes")) ?? 0 }
  private func shown(_ r: Readout) -> Int { Int(token(r, "askShown")) ?? 0 }
  private func token(_ r: Readout, _ key: String) -> String {
    r.raw.split(separator: " ").first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) } ?? ""
  }

  /// Saves what the screen shows (when a folder is given).
  private func shot(_ name: String) {
    guard let dir = Self.shots else { return }
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(device)-\(name).png"))
  }

  private func path(_ points: [CGPoint], over duration: TimeInterval) -> MultiTouch.Finger {
    var f = MultiTouch.Finger(start: points[0], lift: 0)
    let step = duration / Double(max(points.count - 1, 1))
    for p in points.dropFirst() { f.move(to: p, over: step) }
    return f
  }

  private func rectangle(_ r: CGRect, perSide: Int = 8) -> [CGPoint] {
    let c = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    var out: [CGPoint] = []
    for i in 0..<4 {
      let a = c[i], b = c[(i + 1) % 4]
      for k in 0..<perSide { let t = CGFloat(k) / CGFloat(perSide); out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
    }
    out.append(c[0])
    return out
  }

  private func tap(_ p: CGPoint) {
    var f = MultiTouch.Finger(start: p, lift: 0)
    f.hold(until: 0.08)
    MultiTouch.perform([f], settle: 0.5)
  }

  /// Launches on a filled first page, lassoes part of it and opens the lasso's menu.
  @discardableResult
  private func lassoAndMenu(address: Bool = true, strokes: Int = 300, extra: [String] = []) throws -> Readout {
    try launch(pages: 3, extra: Self.filled(strokes) + (address ? ["-RAVENINK_FAKE_ORCA", Self.fake] : []) + extra)
    return try lassoAndMenuAgain()
  }

  /// A loop round part of the first page, then a tap inside it: the lasso's menu (the app is already running).
  @discardableResult
  private func lassoAndMenuAgain() throws -> Readout {
    let r = try atRest("at rest")
    baseline = r
    let a = r.viewPoint(of: CGPoint(x: 40, y: Self.pageTop + 200)), b = r.viewPoint(of: CGPoint(x: 340, y: Self.pageTop + 440))
    MultiTouch.perform([path(rectangle(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)), over: 1.6)], settle: 0.8)
    let selected = try readout(where: { $0.selected > 0 && !$0.selLifted && !$0.loopUp }, "the loop selected something")
    let box = try XCTUnwrap(selected.selViewBox)
    tap(CGPoint(x: box.midX, y: box.midY))
    return try readout(where: { $0.menuUp && $0.selected > 0 }, "a tap inside the area brought the menu up")
  }

  /// Lasso, Ask, type the question, Send. Returns when the bar shows it is working.
  @discardableResult
  private func ask(_ question: String, address: Bool = true, extra: [String] = []) throws -> Readout {
    try lassoAndMenu(address: address, extra: extra)
    return try askFromMenu(question)
  }

  /// Ask in the lasso's menu, type the question, Send.
  @discardableResult
  private func askFromMenu(_ question: String) throws -> Readout {
    tapMenuEntry("Ask")
    XCTAssertTrue(app.otherElements["ask-bar"].waitForExistence(timeout: 5), "the bar opens")
    let field = app.textFields["ask-field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText(question)
    shot("bar-open")
    app.buttons["ask-send"].tap()
    return try readout(where: { self.stage($0) != "composing" }, "the question was sent")
  }

  /// The moment some strokes are on the page and the answer is still coming (the label keeps changing then: `readout(where:)` waits for it to stand still, so this reads it directly).
  private func drawingRightNow(timeout: TimeInterval = 30) throws -> Readout {
    let label = app.staticTexts["ink-readout"]
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let r = Readout(label.label), stage(r) == "drawing", shown(r) >= 2 { return r }
      Thread.sleep(forTimeInterval: 0.1)
    }
    throw NSError(domain: "AskUITests", code: 1, userInfo: [NSLocalizedDescriptionKey: "no moment with strokes on the page and the answer still coming: \(label.label)"])
  }

  private func answered(_ timeout: TimeInterval = 40) throws -> Readout {
    try readout(where: { self.stage($0) == "answered" && self.drawn($0) > 0 && self.shown($0) == self.drawn($0) }, "the answer is over and drawn", timeout: timeout)
  }

  /// What the fake saw of the latest ask, once `ready` says so (its calls arrive a moment after the screen changes).
  private func latestAsk(until ready: ([String: Any]) -> Bool = { _ in true }) throws -> [String: Any] {
    var last: [String: Any] = [:]
    let deadline = Date().addingTimeInterval(8)
    repeat {
      last = try fetchLatestAsk()
      if ready(last) { return last }
      Thread.sleep(forTimeInterval: 0.3)
    } while Date() < deadline
    return last
  }

  private func fetchLatestAsk() throws -> [String: Any] {
    var result: [String: Any] = [:]
    let semaphore = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: URL(string: Self.fake + "/_debug/latest")!) { data, _, _ in
      result = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
      semaphore.signal()
    }.resume()
    _ = semaphore.wait(timeout: .now() + 10)
    return result
  }

  // MARK: The flow

  func testAskDrawKeepUndo() throws {
    let before = try ask("[slow] what is this?")
    let base = baseline.strokes
    let working = try readout(where: { ["working", "drawing", "answered"].contains(self.stage($0)) }, "it is working")
    XCTAssertEqual(working.selected, 0, "the lasso let go of the area")
    XCTAssertTrue(app.otherElements["ask-area"].exists, "the asked area stays marked")
    shot("working")
    let drawingNow = try drawingRightNow()
    XCTAssertEqual(drawingNow.undo, before.undo, "a draft is not his ink: nothing to undo")
    shot("drawing")
    let done = try answered()
    XCTAssertEqual(done.undo, before.undo, "still a draft: nothing saved, nothing his")
    XCTAssertTrue(app.buttons["ask-keep"].exists && app.buttons["ask-clear"].exists)
    XCTAssertTrue(app.staticTexts["ask-text-line"].exists, "the rare text line is one line by the bar")
    shot("answered")
    let count = drawn(done)
    app.buttons["ask-keep"].tap()
    let kept = try readout(where: { self.stage($0) == "closed" && $0.strokes == base + count }, "the bar goes and every stroke of the draft is his ink now")
    XCTAssertEqual(kept.undo, before.undo + 1, "ONE undo step")
    XCTAssertEqual(shown(kept), 0, "the draft layer is empty")
    XCTAssertFalse(app.otherElements["ask-bar"].exists)
    shot("kept")
    app.buttons["undo-button"].tap()
    let undone = try readout(where: { $0.strokes == base }, "one undo takes the whole drawing off")
    XCTAssertEqual(undone.undo, before.undo)
  }

  func testClearLeavesNothing() throws {
    let before = try ask("[burst] draw something")
    _ = try answered()
    app.buttons["ask-clear"].tap()
    let cleared = try readout(where: { self.stage($0) == "closed" && $0.strokes == self.baseline.strokes }, "the bar goes and the page is as it was")
    XCTAssertEqual(cleared.undo, before.undo, "nothing to undo: nothing was kept")
    XCTAssertEqual(shown(cleared), 0)
    XCTAssertFalse(app.otherElements["ask-area"].exists, "the mark goes with the bar")
  }

  func testClosingWhileItRunsCancels() throws {
    let before = try ask("[late] take your time")
    XCTAssertTrue(app.descendants(matching: .any)["ask-status"].waitForExistence(timeout: 5), "a calm working line while nothing is drawn")
    XCTAssertFalse(app.buttons["ask-keep"].exists)
    shot("waiting")
    try lassoAndMenuAgain()
    XCTAssertFalse(revealMenuEntry("Ask").isEnabled, "one question at a time: greyed out while an answer runs")
    shot("ask-greyed")
    app.buttons["ask-close"].tap()
    let closed = try readout(where: { self.stage($0) == "closed" && $0.strokes == self.baseline.strokes }, "the bar goes")
    XCTAssertEqual(shown(closed), 0)
    XCTAssertEqual(try latestAsk(until: { $0["closed"] as? Bool == true })["closed"] as? Bool, true, "closing the bar closes the connection: the server sees it go")
  }

  func testADroppedConnectionKeepsWhatWasDrawnAndOffersAskAgain() throws {
    try ask("[drop] explain")
    let failed = try readout(where: { self.stage($0) == "failed" && self.shown($0) == self.drawn($0) && self.drawn($0) > 0 }, "the connection dropped before the end")
    XCTAssertEqual(app.staticTexts["ask-error"].label, "the answer stopped early")
    XCTAssertEqual(app.textFields["ask-field"].value as? String, "[drop] explain", "the question is kept")
    XCTAssertTrue(app.buttons["ask-retry"].exists, "Ask again")
    XCTAssertTrue(app.buttons["ask-keep"].exists, "what was drawn can be kept")
    shot("dropped")
    let count = drawn(failed)
    app.buttons["ask-keep"].tap()
    _ = try readout(where: { self.stage($0) == "closed" && $0.strokes == self.baseline.strokes + count }, "each stroke once")
  }

  func testAFollowUpInTheSameBarKeepsTheConversationAndOneKeepDecidesBoth() throws {
    try ask("[burst] first")
    let first = try answered()
    let firstCount = drawn(first)
    let field = app.textFields["ask-field"]
    field.tap()
    field.typeText("[draw] and then?")
    app.buttons["ask-send"].tap()
    let both = try readout(where: { self.stage($0) == "answered" && self.drawn($0) > firstCount && self.shown($0) == self.drawn($0) }, "the follow-up is drawn too", timeout: 40)
    let seen = try latestAsk()
    XCTAssertEqual(seen["messages"] as? Int, 3, "the question, its answer and the follow-up")
    app.buttons["ask-keep"].tap()
    let kept = try readout(where: { self.stage($0) == "closed" && $0.strokes == self.baseline.strokes + self.drawn(both) }, "both drawings are his ink")
    XCTAssertEqual(kept.undo, baseline.undo + 1, "one undo step for both")
  }

  func testAnErrorKeepsTheQuestionAndAskAgainIsThere() throws {
    try ask("[error] why")
    let failed = try readout(where: { self.stage($0) == "failed" }, "it failed")
    XCTAssertEqual(app.staticTexts["ask-error"].label, "the agent ran out of budget")
    XCTAssertEqual(app.textFields["ask-field"].value as? String, "[error] why", "the typed question is still there")
    XCTAssertTrue(app.buttons["ask-retry"].exists)
    XCTAssertTrue(app.buttons["ask-keep"].exists, "what was drawn before the error can still be kept")
    shot("error")
    _ = failed
    app.buttons["ask-retry"].tap()
    _ = try readout(where: { self.stage($0) == "failed" }, "it failed again, the same way")
    XCTAssertEqual(app.textFields["ask-field"].value as? String, "[error] why")
    XCTAssertEqual(drawn(try readout(where: { self.stage($0) == "failed" }, "still failed")), 1, "the failed attempt's line was replaced, not stacked")
  }

  func testAskWithoutAnAddressOpensSettingsWithAnExplanation() throws {
    try lassoAndMenu(address: false)
    tapMenuEntry("Ask")
    XCTAssertTrue(app.textFields["settings-ask-url"].waitForExistence(timeout: 5), "Settings opens")
    XCTAssertTrue(app.staticTexts["settings-ask-needed"].exists, "and says why")
    XCTAssertEqual(app.textFields["settings-ask-url"].value as? String, "https://…", "empty: nothing is guessed (the placeholder shows)")
    shot("no-address")
    XCTAssertFalse(app.otherElements["ask-bar"].exists, "no bar without an address")
    app.buttons["settings-done"].tap()
  }

  // MARK: How it feels

  /// A long answer (about 1 500 strokes) drawing on a page of 3 000 strokes: the frames while it is sent (the picture of the area is made) and while it draws.
  func testALongAnswerOnABusyPageStaysSmooth() throws {
    try lassoAndMenu(strokes: 3000)
    tapMenuEntry("Ask")
    let field = app.textFields["ask-field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("[essay] write a lot")
    let r = try atRest("at rest")
    let empty = r.viewPoint(of: CGPoint(x: 560, y: Self.pageTop + 700))
    tap(empty)   // a touch starts a new measurement of the frames
    app.buttons["ask-send"].tap()
    let label = app.staticTexts["ink-readout"]
    var sending: Readout?
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline, sending == nil {
      if let now = Readout(label.label), shown(now) > 0 { sending = now }
      Thread.sleep(forTimeInterval: 0.05)
    }
    let send = try XCTUnwrap(sending, "the first strokes came")
    tap(empty)   // and again, from here the pen draws
    let done = try answered(60)
    print("ASK-FRAMES send: frames=\(send.frames) worstMs=\(send.worstMs) workMs=\(send.workMs) dropped=\(send.dropped)")
    print("ASK-FRAMES draw: strokes=\(drawn(done)) frames=\(done.frames) worstMs=\(done.worstMs) workMs=\(done.workMs) dropped=\(done.dropped)")
    shot("essay")
    assertSmooth(done, "a long answer drawing over 3 000 strokes")
    XCTAssertLessThanOrEqual(send.worstMs, frameBudgetMs * 2, "sending (the picture of the area) is at most two slots long")
  }
}
