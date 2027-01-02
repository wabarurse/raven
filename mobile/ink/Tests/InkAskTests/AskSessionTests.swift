import XCTest
import InkCore
@testable import InkAsk

@MainActor
private final class FakeDrafts: AskDraftHost {
  var sinks: [RecordingSink] = []
  var discarded: [AskDrawSink] = []
  var cleared = 0

  func beginDraft() -> AskDrawSink {
    let sink = RecordingSink()
    sinks.append(sink)
    return sink
  }
  func discardDraft(_ draft: AskDrawSink) { discarded.append(draft); sinks.removeAll { $0 === draft } }
  var draftHasInk: Bool { sinks.contains { !$0.draws.isEmpty } }
  func clearDrafts() { cleared += 1; sinks = [] }
}

@MainActor
private final class FakeRequests: AskRequestSource {
  var fail: Error?
  var made: [AskRequest] = []
  func makeRequest(conversation: AskConversation, question: String) async throws -> AskRequest {
    if let fail { throw fail }
    let request = sampleRequest(question: question, history: conversation.turns, conversation: conversation.id)
    made.append(request)
    return request
  }
}

private final class StageLog: AskSessionObserver {
  var stages: [AskStage] = []
  func askSession(_ session: AskSession, didChange state: AskSessionState) {
    if stages.last != state.stage { stages.append(state.stage) }
  }
}

/// The whole of a card's conversation against a scripted server: the session, the real client, a fake draft. What the screens add (views, the renderer, the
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

  private func isFailed(_ state: AskSessionState) -> Bool { if case .failed = state.stage { return true } else { return false } }

  private func answer(_ extra: [String] = []) -> ScriptedTransport.Connection {
    .init(steps: [.events([beat, bubbleChunk("sage"), opLine(smallLine)] + extra + [finishChunk, doneMark])])
  }

  func testFromTheMenuToAnAnswer() async {
    let session = session([answer()])
    XCTAssertEqual(session.state.stage, .closed)
    session.open()
    session.setQuestion("why is the sky blue?")
    XCTAssertTrue(session.state.canSend)
    session.send()
    XCTAssertEqual(session.state.stage, .working, "sent: a calm working state until the first stroke")
    await settle(session) { $0.stage == .answered }
    XCTAssertEqual(session.state.stage, .answered)
    XCTAssertTrue(drafts.draftHasInk)
    XCTAssertEqual(session.state.bubble, "sage", "who answers, for a small quiet name in the card's header")
    XCTAssertEqual(session.state.question, "", "the field is ready for a follow-up")
    XCTAssertEqual(requests.made.map(\.question), ["why is the sky blue?"])
    XCTAssertEqual(session.transcript, [AskConversation.Turn(question: "why is the sky blue?", answer: smallLine + "\n")], "what the card keeps of the conversation")
    XCTAssertEqual(log.stages, [.composing, .working, .drawing, .answered])
    XCTAssertEqual(transport.requests.count, 1, "one request, one response: nothing else is sent")
  }

  func testDeletingTheCardClearsTheDrafts() async {
    let session = session([answer()])
    session.open(); session.setQuestion("q"); session.send()
    await settle(session) { $0.stage == .answered }
    session.close()
    XCTAssertEqual(drafts.cleared, 1)
    XCTAssertEqual(session.state.stage, .closed)
  }

  func testClosingWhileItRunsClosesTheConnectionAndStopsApplyingLines() async {
    let session = session([.init(steps: [.events([opLine(smallLine)]), .wait(0.15), .events([opLine(smallLine)]), .hang])])
    session.open(); session.setQuestion("q"); session.send()
    await settle(session) { $0.stage == .drawing }
    XCTAssertEqual(session.state.stage, .drawing)
    session.close()
    XCTAssertEqual(session.state.stage, .closed)
    XCTAssertEqual(drafts.cleared, 1)
    await settle(session, until: { _ in self.transport.closed == 1 })
    XCTAssertEqual(transport.closed, 1, "closing is closing the connection")
    try? await Task.sleep(nanoseconds: 400_000_000)
    XCTAssertTrue(drafts.sinks.isEmpty, "no line reaches a draft after the close")
  }

  func testAFollowUpKeepsTheConversationAndSendsWhatWasSaid() async {
    let session = session([answer(), answer()])
    session.open(); session.setQuestion("first"); session.send()
    await settle(session) { $0.stage == .answered }
    session.setQuestion("and then?")
    XCTAssertTrue(session.state.canSend, "a follow-up is possible in the same bar")
    session.send()
    await settle(session) { $0.stage == .answered && self.requests.made.count == 2 }
    XCTAssertEqual(drafts.sinks.count, 2, "each ask has a draft of its own, both on the card")
    let second = requests.made[1]
    XCTAssertEqual(second.raven.conversation, requests.made[0].raven.conversation, "the same conversation")
    XCTAssertEqual(second.history, [AskConversation.Turn(question: "first", answer: smallLine + "\n")], "the turn before, with the answer as it was received")
    XCTAssertEqual(session.transcript.map(\.question), ["first", "and then?"])
  }

  func testACardThatComesBackIsAConversationAgain() async {
    let turns = [AskConversation.Turn(question: "first", answer: smallLine + "\n")]
    let session = session([answer()])
    session.restore(turns: turns, textLine: "that is it")
    XCTAssertEqual(session.state.stage, .answered, "a follow-up may be asked")
    XCTAssertEqual(session.state.textLine, "that is it")
    session.setQuestion("and?"); session.send()
    await settle(session) { $0.stage == .answered && self.requests.made.count == 1 }
    XCTAssertEqual(requests.made[0].history, turns, "the restored turns are sent with the next question")
    XCTAssertEqual(session.transcript.map(\.question), ["first", "and?"])
  }

  func testTheTranscriptHoldsWhatWasReceivedOfARunningAnswer() async {
    let session = session([.init(steps: [.events([opLine(smallLine)]), .hang])])
    session.open(); session.setQuestion("q"); session.send()
    await settle(session) { $0.stage == .drawing }
    XCTAssertEqual(session.transcript, [AskConversation.Turn(question: "q", answer: smallLine + "\n")], "a card deleted mid-draw keeps its answer so far, for its undo")
    session.close()
  }

  func testWhatEachProblemSays() async {
    let body: (String) -> ScriptedTransport.Step = { .data(Data(#"{"error":{"message":"\#($0)"}}"#.utf8)) }
    let cases: [(name: String, connection: ScriptedTransport.Connection, says: String)] = [
      ("unreachable", .init(refuse: true), "can't reach orca — on tailscale?"),
      ("not allowed", .init(status: 403, steps: [body("Tailscale login is not allowed")]), "not allowed from this device"),
      ("busy", .init(status: 503, steps: [body("3 questions are already being answered")]), "3 questions are already being answered"),
      ("still answering", .init(status: 409, steps: [body("this conversation is already answering")]), "still answering the last one"),
      ("dropped", .init(steps: [.events([opLine(smallLine)]), .fail]), "the answer stopped early"),
      ("agent", .init(steps: [.events([errorEvent("the agent ran out of budget")])]), "the agent ran out of budget"),
    ]
    for item in cases {
      let session = session(Array(repeating: item.connection, count: item.connection.status == 409 ? 3 : 1))
      session.open(); session.setQuestion("keep me"); session.send()
      await settle(session, until: isFailed, timeout: 4)
      guard case .failed(let problem) = session.state.stage else { XCTFail("\(item.name): \(session.state.stage)"); continue }
      XCTAssertEqual(problem.message, item.says, item.name)
      XCTAssertEqual(session.state.question, "keep me", "\(item.name): the typed question stays for Ask again")
      XCTAssertTrue(session.state.canSend, "\(item.name): Ask again is on offer")
    }
  }

  func testAskAgainSendsTheSameQuestionAndDropsTheFailedDrawing() async {
    let failing = ScriptedTransport.Connection(steps: [.events([opLine(smallLine), errorEvent("boom")])])
    let session = session([failing, answer()])
    session.open(); session.setQuestion("explain"); session.send()
    await settle(session, until: isFailed)
    XCTAssertTrue(drafts.draftHasInk, "what was drawn before the error stays on the card")
    let first = drafts.sinks.first
    session.send()
    XCTAssertEqual(drafts.discarded.count, 1, "the failed attempt's drawing goes before the next one draws")
    XCTAssertTrue(drafts.discarded.first === first)
    await settle(session) { $0.stage == .answered }
    XCTAssertEqual(requests.made.map(\.question), ["explain", "explain"])
    XCTAssertTrue(requests.made[1].history.isEmpty, "a failed answer is not part of the conversation")
  }

  func testAnAnswerWithNothingInItSaysSo() async {
    let session = session([.init(steps: [.events([beat, bubbleChunk("sage"), finishChunk, doneMark])])])
    session.open(); session.setQuestion("q"); session.send()
    await settle(session) { $0.stage == .answered }
    XCTAssertEqual(session.state.textLine, "nothing was drawn")
  }

  func testAPictureThatCannotBeMadeIsAProblemNotACrash() async {
    let session = session([answer()])
    requests.fail = AskProblem.selection("that page is gone")
    session.open(); session.setQuestion("q"); session.send()
    await settle(session, until: isFailed)
    XCTAssertEqual(session.state.stage, .failed(.selection("that page is gone")))
    XCTAssertTrue(transport.requests.isEmpty, "nothing was sent")
  }

  func testNoAddressNoSend() async {
    let session = session([], address: false)
    session.open(); session.setQuestion("q"); session.send()
    await settle(session, until: isFailed)
    XCTAssertEqual(session.state.stage, .failed(.noAddress))
    XCTAssertTrue(transport.requests.isEmpty)
  }

  func testTheTextIsOneShortLine() async {
    let session = session([.init(steps: [.events([chunk("that is newton's law\n"), chunk(#"{"k":"say","text":"second line"}"# + "\n"), finishChunk, doneMark])])])
    session.open(); session.setQuestion("q"); session.send()
    await settle(session) { $0.stage == .answered }
    XCTAssertEqual(session.state.textLine, "second line", "the newest line replaces the one before")
    XCTAssertFalse(drafts.draftHasInk, "text alone draws nothing")
  }
}
