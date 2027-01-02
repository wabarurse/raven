import XCTest
import InkCore
@testable import InkAsk

@MainActor
private final class FakeDrafts: AskDraftHost {
  var sinks: [RecordingSink] = []
  var discarded: [AskDrawSink] = []
  var kept = 0
  var cleared = 0

  func beginDraft() -> AskDrawSink {
    let sink = RecordingSink()
    sinks.append(sink)
    return sink
  }
  func discardDraft(_ draft: AskDrawSink) { discarded.append(draft); sinks.removeAll { $0 === draft } }
  var draftHasInk: Bool { sinks.contains { !$0.draws.isEmpty } }
  func keepDrafts() -> Bool { kept += 1; sinks = []; return true }
  func clearDrafts() { cleared += 1; sinks = [] }
}

@MainActor
private final class FakeRequests: AskRequestSource {
  var fail: Error?
  var made: [String] = []
  func makeRequest(id: String, question: String) async throws -> AskRequest {
    if let fail { throw fail }
    made.append(question)
    return makeTestRequest(id: id, question: question)
  }
}

private func makeTestRequest(id: String, question: String) -> AskRequest {
  var request = makeRequest(id: id)
  request.question = question
  return request
}

private final class StageLog: AskSessionObserver {
  var stages: [AskStage] = []
  func askSession(_ session: AskSession, didChange state: AskSessionState) {
    if stages.last != state.stage { stages.append(state.stage) }
  }
}

/// The whole of a question bar's life against a scripted server: the session, the real client, a fake draft. What the screens add (views, the renderer, the
/// notebook) is in the UI tests.
@MainActor
final class AskSessionTests: XCTestCase {
  private var drafts = FakeDrafts()
  private var requests = FakeRequests()
  private var log = StageLog()
  private var transport: ScriptedTransport!

  private func session(_ connections: [ScriptedTransport.Connection], address: Bool = true) -> AskSession {
    drafts = FakeDrafts()
    requests = FakeRequests()
    log = StageLog()
    transport = ScriptedTransport(connections)
    let session = AskSession(requests: requests, drafts: drafts) { [transport] sink in
      address ? AskClient(transport: transport!, configuration: .quick, sink: sink) : nil
    }
    session.observers.add(log)
    return session
  }

  private func settle(_ session: AskSession, until done: (AskSessionState) -> Bool, timeout: TimeInterval = 3) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !done(session.state), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
  }

  private func answer(_ extra: [String] = []) -> ScriptedTransport.Connection {
    .init(steps: [.lines([line(1, "start"), drawLine(2, "d1", smallLine)] + extra + [line(3 + extra.count, "done")])])
  }

  func testFromTheMenuToKeep() async {
    let session = session([answer()])
    XCTAssertEqual(session.state.stage, .closed)
    session.open()
    session.setQuestion("why is the sky blue?")
    XCTAssertTrue(session.state.canSend)
    session.send()
    XCTAssertEqual(session.state.stage, .working, "sent: a calm working state until the first stroke")
    await settle(session) { $0.stage == .answered }
    XCTAssertEqual(session.state.stage, .answered)
    XCTAssertTrue(session.state.hasDraft, "what was drawn waits for a decision")
    XCTAssertEqual(session.state.question, "", "the field is ready for a follow-up")
    XCTAssertEqual(requests.made, ["why is the sky blue?"])
    XCTAssertEqual(drafts.kept, 0, "nothing is kept by itself")

    session.keep()
    XCTAssertEqual(drafts.kept, 1)
    XCTAssertEqual(session.state, AskSessionState(), "the bar goes")
    XCTAssertEqual(log.stages, [.composing, .working, .drawing, .answered, .closed])
    await settle(session, until: { _ in self.transport.sent(to: "/outcome").count == 1 })
    XCTAssertEqual(transport.sent(to: "/outcome").first?.json?["kept"]?.bool, true, "orca is told the drawing was kept")
  }

  func testClearAndCloseDropTheDraftAndKeepNothing() async {
    let session = session([answer()])
    session.open(); session.setQuestion("q"); session.send()
    await settle(session) { $0.stage == .answered }
    session.clear()
    XCTAssertEqual(drafts.cleared, 1)
    XCTAssertEqual(drafts.kept, 0)
    XCTAssertEqual(session.state.stage, .closed)
    await settle(session, until: { _ in self.transport.sent(to: "/outcome").count == 1 })
    XCTAssertEqual(transport.sent(to: "/outcome").first?.json?["kept"]?.bool, false)
  }

  func testClosingWhileItRunsCancelsAndStopsApplyingLines() async {
    let session = session([.init(steps: [.lines([line(1, "start"), drawLine(2, "d1", smallLine)]), .wait(0.3), .lines([drawLine(3, "d2", smallLine)]), .hang])])
    session.open(); session.setQuestion("q"); session.send()
    await settle(session) { $0.hasDraft }
    XCTAssertEqual(session.state.stage, .drawing)
    session.close()
    XCTAssertEqual(session.state.stage, .closed)
    XCTAssertEqual(drafts.cleared, 1)
    await settle(session, until: { _ in !self.transport.sent(to: "/cancel").isEmpty })
    XCTAssertEqual(transport.sent(to: "/cancel").count, 1, "the server is told")
    try? await Task.sleep(nanoseconds: 400_000_000)
    XCTAssertEqual(drafts.kept, 0)
    XCTAssertTrue(drafts.sinks.isEmpty, "no line reaches a draft after the close")
  }

  func testAFollowUpGrowsTheSameDraftAndOneKeepDecidesAll() async {
    let session = session([answer(), answer()])
    session.open(); session.setQuestion("first"); session.send()
    await settle(session) { $0.stage == .answered }
    session.setQuestion("and then?")
    XCTAssertTrue(session.state.canSend, "a follow-up is possible in the same bar")
    session.send()
    await settle(session) { $0.stage == .answered && self.requests.made.count == 2 }
    XCTAssertEqual(drafts.sinks.count, 2, "each ask has a draft of its own, both undecided")
    XCTAssertEqual(drafts.kept, 0)
    session.keep()
    XCTAssertEqual(drafts.kept, 1, "one decision for both")
    await settle(session, until: { _ in self.transport.sent(to: "/outcome").count == 2 })
    XCTAssertEqual(transport.sent(to: "/outcome").count, 2, "both asks are told")
  }

  func testWhatEachProblemSays() async {
    let cases: [(name: String, connections: [ScriptedTransport.Connection], says: String)] = [
      ("unreachable", Array(repeating: .init(refuse: true), count: 12), "can't reach orca — on tailscale?"),
      ("not allowed", [.init(status: 403, steps: [.data(Data(#"{"error":"not allowed from this device"}"#.utf8))])], "not allowed from this device"),
      ("busy", Array(repeating: .init(status: 503, steps: [.data(Data(#"{"error":"20 questions are waiting"}"#.utf8))]), count: 12), "20 questions are waiting"),
      ("lost", [.init(steps: [.lines([line(1, "start")]), .fail]), .init(status: 404, steps: [])], "the answer was lost"),
      ("agent", [.init(steps: [.lines([line(1, "start"), line(2, "error", #""message":"the agent ran out of budget""#)])])], "the agent ran out of budget"),
    ]
    for item in cases {
      let session = session(item.connections)
      session.open(); session.setQuestion("keep me"); session.send()
      await settle(session, until: { if case .failed = $0.stage { return true } else { return false } }, timeout: 6)
      guard case .failed(let problem) = session.state.stage else { XCTFail("\(item.name): \(session.state.stage)"); continue }
      XCTAssertEqual(problem.message, item.says, item.name)
      XCTAssertEqual(session.state.question, "keep me", "\(item.name): the typed question stays for Try again")
      XCTAssertTrue(session.state.canSend, "\(item.name): Try again is on offer")
    }
  }

  func testTryAgainSendsTheSameQuestionAndDropsTheFailedDrawing() async {
    let failing = ScriptedTransport.Connection(steps: [.lines([line(1, "start"), drawLine(2, "d1", smallLine), line(3, "error", #""message":"boom""#)])])
    let session = session([failing, answer()])
    session.open(); session.setQuestion("explain"); session.send()
    await settle(session, until: { if case .failed = $0.stage { return true } else { return false } })
    XCTAssertTrue(session.state.hasDraft, "what was drawn before the error is still there to keep")
    let first = drafts.sinks.first
    session.send()
    XCTAssertEqual(drafts.discarded.count, 1, "the failed attempt's drawing goes before the next one draws")
    XCTAssertTrue(drafts.discarded.first === first)
    await settle(session) { $0.stage == .answered }
    XCTAssertEqual(requests.made, ["explain", "explain"])
  }

  func testAPictureThatCannotBeMadeIsAProblemNotACrash() async {
    let session = session([answer()])
    requests.fail = AskProblem.selection("that page is gone")
    session.open(); session.setQuestion("q"); session.send()
    await settle(session, until: { if case .failed = $0.stage { return true } else { return false } })
    XCTAssertEqual(session.state.stage, .failed(.selection("that page is gone")))
    XCTAssertTrue(transport.streamRequests.isEmpty, "nothing was sent")
  }

  func testNoAddressNoSend() async {
    let session = session([], address: false)
    session.open(); session.setQuestion("q"); session.send()
    await settle(session, until: { if case .failed = $0.stage { return true } else { return false } })
    XCTAssertEqual(session.state.stage, .failed(.noAddress))
    XCTAssertTrue(transport.streamRequests.isEmpty)
  }

  func testTextIsOneShortLine() async {
    let session = session([.init(steps: [.lines([line(1, "start"), line(2, "text", #""text":"that is ""#), line(3, "text", #""text":"newton's law\nsecond line""#), line(4, "done")])])])
    session.open(); session.setQuestion("q"); session.send()
    await settle(session) { $0.stage == .answered }
    XCTAssertEqual(session.state.textLine, "that is newton's law second line")
    XCTAssertFalse(session.state.hasDraft, "text alone leaves nothing to keep")
    XCTAssertEqual(AskSession.append(String(repeating: "x", count: 500), to: nil).count, 160)
  }
}
