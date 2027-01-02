import XCTest
import UIKit

/// "Ask", end to end against the fake orca (`scripts/fake-orca.ts`, started by `scripts/test-ask-ui.sh` on 127.0.0.1:8917 and nowhere else): lasso a part of a page,
/// Ask, type a question, and watch the answer being drawn on a card of its own beside the area (the page is never drawn on), then delete the card at every moment of
/// its life (and undo it), collapse, move and resize it, write on the page around it, follow up below the earlier answer, a dropped connection and an error, two cards,
/// and Ask with no address. The fake picks its script from the question (`[drop] why?`). What is proved here is what the screens add to the engine's own tests (the
/// client, the drafts and the playback are tested on the Mac). Each run takes the simulator's screenshots into `ASK_SHOTS_DIR` when it is set
/// (`TEST_RUNNER_ASK_SHOTS_DIR`).
final class AskUITests: InkTestCase {
  static let fake = ProcessInfo.processInfo.environment["RAVEN_ASK_FAKE_URL"] ?? "http://127.0.0.1:8917"
  static let shots = ProcessInfo.processInfo.environment["ASK_SHOTS_DIR"].flatMap { $0.isEmpty ? nil : $0 }
  /// A small area near the left edge of page 1 (a card fits to its right) and a wide one (no room at either side: the card goes below).
  static let small = CGRect(x: 20, y: 320, width: 180, height: 180)
  static let wide = CGRect(x: 40, y: 660, width: 520, height: 90)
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

  private var drawing: XCUIElement { app.descendants(matching: .any)["ask-card-drawing"] }
  private var status: XCUIElement { app.staticTexts["ask-card-status"] }

  private func drag(from: CGPoint, by delta: CGPoint, over duration: TimeInterval = 0.5) {
    var f = MultiTouch.Finger(start: from, lift: 0)
    f.move(to: CGPoint(x: from.x + delta.x, y: from.y + delta.y), over: duration)
    f.hold(until: duration + 0.2)
    MultiTouch.perform([f], settle: 0.6)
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
  private func lassoAndMenu(address: Bool = true, strokes: Int = 300, area: CGRect = AskUITests.small, extra: [String] = []) throws -> Readout {
    baseline = nil
    try launch(pages: 3, extra: Self.filled(strokes) + (address ? ["-RAVENINK_FAKE_ORCA", Self.fake] : []) + extra)
    return try lassoAndMenuAgain(area: area)
  }

  /// A loop round part of the first page, then a tap inside it: the lasso's menu (the app is already running).
  @discardableResult
  private func lassoAndMenuAgain(area: CGRect = AskUITests.small) throws -> Readout {
    let r = try atRest("at rest")
    if baseline == nil { baseline = r }
    let a = r.viewPoint(of: CGPoint(x: area.minX, y: Self.pageTop + area.minY)), b = r.viewPoint(of: CGPoint(x: area.maxX, y: Self.pageTop + area.maxY))
    MultiTouch.perform([path(rectangle(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)), over: 1.6)], settle: 0.8)
    let selected = try readout(where: { $0.selected > 0 && !$0.selLifted && !$0.loopUp }, "the loop selected something")
    let box = try XCTUnwrap(selected.selViewBox)
    tap(CGPoint(x: box.midX, y: box.midY))
    return try readout(where: { $0.menuUp && $0.selected > 0 }, "a tap inside the area brought the menu up")
  }

  /// Lasso, Ask, type the question, Send. Returns when the bar shows it is working.
  @discardableResult
  private func ask(_ question: String, address: Bool = true, area: CGRect = AskUITests.small, extra: [String] = []) throws -> Readout {
    try lassoAndMenu(address: address, area: area, extra: extra)
    return try askFromMenu(question)
  }

  /// Ask in the lasso's menu, type the question, Send.
  @discardableResult
  private func askFromMenu(_ question: String) throws -> Readout {
    tapMenuEntry("Ask")
    XCTAssertTrue(app.otherElements["ask-bar"].waitForExistence(timeout: 5), "the bar opens")
    XCTAssertTrue(drawing.waitForExistence(timeout: 5), "a card opens beside the area")
    let field = app.textFields["ask-field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText(question)
    shot("card-open")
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

  func testTheAnswerIsDrawnOnACardBesideTheArea() throws {
    let before = try ask("[slow] [think4000] what is this?")
    let base = baseline.strokes
    XCTAssertTrue(app.otherElements["ask-area"].exists, "the asked area stays marked")
    let card = drawing.frame
    XCTAssertGreaterThan(card.minX, baseline.viewPoint(of: CGPoint(x: AskUITests.small.maxX, y: 0)).x, "the card sits to the right of the area")
    XCTAssertTrue(status.waitForExistence(timeout: 5), "the card says it is thinking, calmly")
    XCTAssertEqual(status.label, "thinking…")
    shot("thinking")
    let working = try drawingRightNow()
    XCTAssertEqual(working.strokes, base, "the page is not drawn on")
    XCTAssertEqual(working.undo, before.undo, "nothing of his to undo")
    shot("mid-draw")
    let done = try answered()
    XCTAssertEqual(done.strokes, base, "the page holds the same strokes after the answer")
    XCTAssertEqual(done.undo, before.undo)
    XCTAssertGreaterThan(drawing.frame.height, card.height + 20, "the card grew with the answer")
    XCTAssertEqual(status.label, "that was slow", "the rare text is one line in the card")
    XCTAssertFalse(app.buttons["ask-keep"].exists, "no draft to keep or clear: the card is the answer")
    shot("answered")
  }

  /// A card goes at any moment, with one tap and no question: thinking, drawing, answered. A running ask's connection is closed, and one undo brings the card back.
  func testDeleteIsOneTapAtEveryMomentAndUndoBringsTheCardBack() throws {
    let cases: [(name: String, script: String, ready: (AskUITests) throws -> Int, running: Bool)] = [
      ("while it thinks", "[late]", { test in XCTAssertTrue(test.status.waitForExistence(timeout: 5)); XCTAssertEqual(test.status.label, "thinking…"); return 0 }, true),
      ("while it draws", "[slow]", { test in _ = try test.drawingRightNow(); return 0 }, true),
      ("when it is answered", "[burst]", { test in test.shown(try test.answered()) }, false),
    ]
    for item in cases {
      let before = try ask("\(item.script) delete me")
      let shownBefore = try item.ready(self)
      app.buttons["ask-card-delete"].tap()
      let gone = try readout(where: { $0.raw.contains("cards=0") }, "\(item.name): the card is gone")
      XCTAssertEqual(gone.undo, before.undo + 1, "\(item.name): one undo step")
      XCTAssertFalse(drawing.exists, "\(item.name): its picture is gone")
      if item.running {
        XCTAssertEqual(try latestAsk(until: { $0["closed"] as? Bool == true })["closed"] as? Bool, true, "\(item.name): the server sees the connection go")
      }
      shot("deleted-\(item.running ? "running" : "answered")")
      app.buttons["undo-button"].tap()
      let back = try readout(where: { $0.raw.contains("cards=1") }, "\(item.name): undo brings the card back")
      XCTAssertEqual(back.undo, before.undo, "\(item.name): the step was undone")
      XCTAssertTrue(drawing.waitForExistence(timeout: 5))
      if !item.running { XCTAssertEqual(shown(try readout(where: { self.shown($0) > 0 }, "its answer is drawn again")), shownBefore, "\(item.name): as it was") }
      app.terminate()
    }
  }

  func testCollapseMoveResizeAndTheCardMenu() throws {
    try ask("[burst] draw something")
    _ = try answered()
    let start = drawing.frame
    // moved by its header
    drag(from: CGPoint(x: start.minX + 40, y: start.minY - 18), by: CGPoint(x: 0, y: 150))
    XCTAssertEqual(drawing.frame.minY - start.minY, 150, accuracy: 12, "the header drags the card")
    let moved = drawing.frame
    // resized by its corner
    let grip = CGPoint(x: moved.maxX - 12, y: moved.maxY - 12)
    drag(from: grip, by: CGPoint(x: 50, y: 0))
    XCTAssertGreaterThan(drawing.frame.width, moved.width + 30, "the corner resizes the card")
    shot("moved-resized")
    // collapsed to a circle, opened by a tap
    app.buttons["ask-card-collapse"].tap()
    let circle = app.buttons["ask-card-circle"]
    XCTAssertTrue(circle.waitForExistence(timeout: 5), "a small circle")
    XCTAssertLessThan(circle.frame.width, 60)
    _ = try readout(where: { $0.raw.contains("collapsed=1") }, "collapsed")
    shot("collapsed")
    circle.tap()
    XCTAssertTrue(drawing.waitForExistence(timeout: 5), "a tap on the circle opens it again")
    // and the circle's long press: open or delete, one tap
    app.buttons["ask-card-collapse"].tap()
    circle.press(forDuration: 1.0)
    XCTAssertTrue(app.buttons["Open"].waitForExistence(timeout: 5) && app.buttons["Delete"].exists, "long press: open or delete")
    shot("circle-menu")
    app.buttons["Delete"].tap()
    _ = try readout(where: { $0.raw.contains("cards=0") }, "deleted from the circle")
  }

  /// A touch on the card never reaches the page below it; the page around it works as before.
  func testTheCardTakesItsTouchesAndThePageKeepsItsOwn() throws {
    try launch(pages: 3, extra: ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "pen", "-RAVENINK_FAKE_ORCA", Self.fake, "-RAVENINK_ASK_AREA", "20,320,180,180"])
    XCTAssertTrue(drawing.waitForExistence(timeout: 10), "the card is open on the area")
    let r = try atRest("at rest")
    let card = drawing.frame
    drag(from: CGPoint(x: card.minX + 40, y: card.midY - 30), by: CGPoint(x: 120, y: 60))
    let onCard = try atRest("after a stroke on the card")
    XCTAssertEqual(onCard.strokes, r.strokes, "a stroke on the card wrote nothing on the page")
    XCTAssertEqual(onCard.undo, r.undo)
    let free = r.viewPoint(of: CGPoint(x: 60, y: Self.pageTop + 600))
    drag(from: free, by: CGPoint(x: 100, y: 40))
    let beside = try readout(where: { $0.undo == r.undo + 1 }, "a stroke beside the card is on the page")
    XCTAssertGreaterThan(beside.strokes, r.strokes)
  }

  /// A follow-up is drawn below the earlier answer, on the same card, and the agent is told how far down that reaches.
  func testAFollowUpGoesBelowTheEarlierAnswer() throws {
    try ask("[replay] dfs")
    let first = try answered()
    let height = drawing.frame.height
    let firstAsk = try latestAsk()
    XCTAssertEqual(firstAsk["cardUsedHeight"] as? Double, 0, "a new card has nothing on it")
    shot("first-answer")
    let field = app.textFields["ask-field"]
    field.tap()
    field.typeText("[replay] dfs-more")
    app.buttons["ask-send"].tap()
    _ = try readout(where: { self.stage($0) == "answered" && self.drawn($0) > self.drawn(first) && self.shown($0) == self.drawn($0) }, "the follow-up is drawn too", timeout: 40)
    let seen = try latestAsk(until: { $0["messages"] as? Int == 3 })
    XCTAssertEqual(seen["messages"] as? Int, 3, "the question, its answer and the follow-up")
    XCTAssertGreaterThan(seen["cardUsedHeight"] as? Double ?? 0, 200, "the agent is told how far down the first answer reaches")
    XCTAssertGreaterThan(drawing.frame.height, height + 60, "the card grew: the new answer is below the old")
    XCTAssertEqual(try readout(where: { _ in true }, "readout").raw.contains("cards=1"), true, "still one card")
    shot("follow-up")
  }

  func testAProblemIsOneLineInTheCardAndAskAgainKeepsTheQuestion() throws {
    let cases: [(script: String, says: String)] = [("[drop]", "the answer stopped early"), ("[error]", "the agent ran out of budget")]
    for item in cases {
      try ask("\(item.script) why")
      _ = try readout(where: { self.stage($0) == "failed" && self.shown($0) == self.drawn($0) }, "\(item.script) failed")
      XCTAssertEqual(status.label, item.says)
      XCTAssertEqual(app.staticTexts["ask-error"].label, item.says, "the bar says it too")
      XCTAssertEqual(app.textFields["ask-field"].value as? String, "\(item.script) why", "the question is kept")
      XCTAssertTrue(app.buttons["ask-retry"].exists, "Ask again")
      shot("problem-\(item.script.dropFirst().dropLast())")
      app.buttons["ask-retry"].tap()
      _ = try readout(where: { self.stage($0) == "failed" && self.shown($0) == self.drawn($0) }, "it failed again, the same way")
      XCTAssertEqual(app.textFields["ask-field"].value as? String, "\(item.script) why")
      XCTAssertEqual(status.label, item.says)
      app.terminate()
    }
  }

  /// Two cards on one page: the second goes below (no room at either side) and the first is not covered; each asks on its own.
  func testTwoCardsAndNoRoom() throws {
    try ask("[burst] first")
    _ = try answered()
    let first = drawing.frame
    app.buttons["ask-close"].tap()
    try lassoAndMenuAgain(area: Self.wide)
    tapMenuEntry("Ask")
    XCTAssertTrue(app.otherElements["ask-bar"].waitForExistence(timeout: 5))
    let field = app.textFields["ask-field"]
    field.tap()
    field.typeText("[burst] second")
    app.buttons["ask-send"].tap()
    let both = try readout(where: { $0.raw.contains("cards=2") && self.stage($0) == "answered" }, "two cards", timeout: 40)
    XCTAssertTrue(both.raw.contains("cards=2"))
    let cards = app.descendants(matching: .any).matching(identifier: "ask-card-drawing").allElementsBoundByIndex.map(\.frame)
    XCTAssertEqual(cards.count, 2)
    XCTAssertFalse(cards[0].intersects(cards[1]), "no card covers another")
    XCTAssertGreaterThan(cards.map(\.minY).max() ?? 0, first.maxY - 1, "no room beside the wide area: the new card is below it")
    shot("two-cards-no-room")
  }

  func testAskWithoutAnAddressOpensSettingsWithAnExplanation() throws {
    try lassoAndMenu(address: false)
    tapMenuEntry("Ask")
    XCTAssertTrue(app.textFields["settings-ask-url"].waitForExistence(timeout: 5), "Settings opens")
    XCTAssertTrue(app.staticTexts["settings-ask-needed"].exists, "and says why")
    XCTAssertEqual(app.textFields["settings-ask-url"].value as? String, "https://…", "empty: nothing is guessed (the placeholder shows)")
    shot("no-address")
    XCTAssertFalse(app.otherElements["ask-bar"].exists, "no bar without an address")
    XCTAssertFalse(drawing.exists, "and no card")
    app.buttons["settings-done"].tap()
  }

  // MARK: How it feels

  /// A long answer (about 1 500 strokes) drawing on a card beside a page of 3 000 strokes: the frames while it is sent (the picture of the area is made) and while it draws.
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
