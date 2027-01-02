import XCTest
import InkCore
@testable import InkAsk

/// The client against a scripted server: one POST, the answer as server-sent events, lines of ops in the text, and every way it can end.
@MainActor
final class AskClientTests: XCTestCase {
  private func run(_ transport: ScriptedTransport, configuration: AskClientConfiguration = .quick, request: AskRequest = sampleRequest()) async -> (end: AskEnd, sink: RecordingSink, client: AskClient) {
    let sink = RecordingSink()
    let client = AskClient(transport: transport, configuration: configuration, sink: sink)
    client.observers.add(sink)
    let end = await client.run(request)
    return (end, sink, client)
  }

  private func answer(_ lines: [String], extra: [String] = []) -> [String] { [beat, bubbleChunk("sage")] + lines.map(opLine) + extra + [finishChunk, doneMark] }

  // MARK: The stream

  func testAnOpIsReadWhereverTheChunksEndOn() async {
    let text = "héllo 😀 日本 ±√"
    let payload = bytes(answer([#"{"k":"text","id":"d1","x":1,"y":2,"size":12,"text":"\#(text)"}"#, smallLine]))
    var cuts = Array(0...payload.count)
    cuts.append(-1)
    for cut in cuts {
      let steps: [ScriptedTransport.Step] = cut < 0 ? payload.map { .data(Data([$0])) } : [.data(payload.prefix(cut)), .data(payload.dropFirst(cut))]
      let result = await run(ScriptedTransport([.init(steps: steps)]))
      XCTAssertEqual(result.end, .finished, "cut \(cut)")
      XCTAssertEqual(result.sink.ids, ["d1", "o2"], "cut \(cut): an op without an id still works")
      guard case .text(let spec) = result.sink.draws.first?.op.shape else { return XCTFail("cut \(cut): not text") }
      XCTAssertEqual(spec.text, text, "cut \(cut)")
    }
  }

  func testTheTextIsCutAnywhereAndReadAsLines() async {
    let whole = [#"{"k":"line","id":"a","from":[1,1],"to":[9,9]}"#, "this is the text line", #"{"k":"say","text":"and this one"}"#, #"{"k":"line","from":[1,1"#, #"{"k":"hologram","x":1}"#, #"{"k":"undo","ids":["a"]}"#, #"{"k":"line","id":"a","from":[2,2],"to":[8,8]}"#]
      .joined(separator: "\n")
    var cuts = Array(whole)
    var pieces: [String] = []
    var rng = SplitMix(seed: 9)
    while !cuts.isEmpty {
      let n = min(Int(rng.next() % 9) + 1, cuts.count)
      pieces.append(String(cuts.prefix(n)))
      cuts.removeFirst(n)
    }
    let transport = ScriptedTransport([.init(steps: [.events([bubbleChunk("sage")] + pieces.map { chunk($0) } + [finishChunk, doneMark])])])
    let result = await run(transport)
    XCTAssertEqual(result.end, .finished)
    XCTAssertEqual(result.sink.ids, ["a", "o2", "o3"], "ids come from the lines; an op without one is numbered by its place; a repeated id is drawn once")
    XCTAssertTrue(result.sink.events.contains(.text("this is the text line")))
    XCTAssertTrue(result.sink.events.contains(.text("and this one")), "a say op is the text line")
    XCTAssertTrue(result.sink.events.contains(.bubble(name: "sage", description: "draws")))
    XCTAssertEqual(result.client.answerText, whole, "the answer's text as it came, for the conversation")
    XCTAssertFalse(result.sink.events.contains { if case .text(let t) = $0 { return t.hasPrefix("{") } else { return false } }, "a broken op is skipped, never shown as words")
    XCTAssertEqual(result.sink.draws.filter { $0.id == "a" }.count, 1, "an id is drawn once")
  }

  func testHeartbeatsAndUnknownThingsAreIgnored() async {
    let result = await run(ScriptedTransport([.init(steps: [.events([beat, ": another\n\n", "event: ping\n\n", "retry: 100\n\n", "data: not json\n\n", "data: {}\n\n", "data: {\"choices\":[]}\n\n", opLine(smallLine), finishChunk, doneMark])])]))
    XCTAssertEqual(result.end, .finished)
    XCTAssertEqual(result.sink.ids, ["o1"])
  }

  func testTheWorkingStateEndsWithTheFirstOp() async {
    let result = await run(ScriptedTransport([.init(steps: [.events([beat, bubbleChunk("sage")]), .wait(0.05), .events([opLine(smallLine), finishChunk, doneMark])])]))
    let phases = result.sink.events.compactMap { event -> AskPhase? in if case .phase(let p) = event { return p } else { return nil } }
    XCTAssertEqual(phases, [.working, .drawing, .ended])
  }

  // MARK: Endings

  func testEveryWayItEnds() async {
    let cases: [(name: String, connection: ScriptedTransport.Connection, end: AskEnd, ids: [String])] = [
      ("done", .init(steps: [.events(answer([smallLine]))]), .finished, ["o1"]),
      ("finish_reason, then the server closes", .init(steps: [.events([opLine(smallLine), finishChunk])]), .finished, ["o1"]),
      ("closed before the end", .init(steps: [.events([opLine(smallLine)])]), .failed(.dropped), ["o1"]),
      ("broken before the end", .init(steps: [.events([opLine(smallLine)]), .fail]), .failed(.dropped), ["o1"]),
      ("an error in the stream", .init(steps: [.events([opLine(smallLine), errorEvent("out of budget")])]), .failed(.agent("out of budget")), ["o1"]),
      ("silence", .init(steps: [.events([beat, opLine(smallLine)]), .hang]), .failed(.dropped), ["o1"]),
      ("403", .init(status: 403, steps: [.data(Data(#"{"error":{"message":"not allowed from this device"}}"#.utf8))]), .failed(.rejected(status: 403, message: "not allowed from this device")), []),
      ("503", .init(status: 503, steps: [.data(Data(#"{"error":{"message":"3 questions are already being answered"}}"#.utf8))]), .failed(.rejected(status: 503, message: "3 questions are already being answered")), []),
      ("no body", .init(status: 400, steps: []), .failed(.rejected(status: 400, message: "")), []),
      ("unreachable", .init(refuse: true), .failed(.unreachable), []),
    ]
    for item in cases {
      let transport = ScriptedTransport([item.connection])
      let result = await run(transport)
      XCTAssertEqual(result.end, item.end, item.name)
      XCTAssertEqual(result.sink.ids, item.ids, item.name)
      XCTAssertEqual(transport.requests.count, 1, "\(item.name): never posted twice on its own")
    }
  }

  func testAnErrorEventEndsTheStreamWithoutDone() async {
    let result = await run(ScriptedTransport([.init(steps: [.events([opLine(smallLine), errorEvent("the agent ran out of budget")])])]))
    XCTAssertEqual(result.end, .failed(.agent("the agent ran out of budget")), "the error's own words, not \"connection lost\"")
  }

  func testAConversationThatIsStillAnsweringIsAskedAgainAFewTimes() async {
    let busy = ScriptedTransport.Connection(status: 409, steps: [.data(Data(#"{"error":{"message":"this conversation is already answering"}}"#.utf8))])
    let ok = ScriptedTransport.Connection(steps: [.events(answer([smallLine]))])
    let recovers = ScriptedTransport([busy, busy, ok])
    let first = await run(recovers)
    XCTAssertEqual(first.end, .finished, "a 409 took nothing: after a moment the same question is accepted")
    XCTAssertEqual(recovers.requests.count, 3)
    let stuck = ScriptedTransport([busy, busy, busy, busy])
    let second = await run(stuck)
    XCTAssertEqual(second.end, .failed(.rejected(status: 409, message: "still answering the last one")))
    XCTAssertEqual(stuck.requests.count, 3, "the first try and two more, as the test's configuration says")
  }

  func testSilenceWithHeartbeatsIsNotAFailure() async {
    let steps: [ScriptedTransport.Step] = [.events([beat]), .wait(0.2), .events([beat]), .wait(0.2), .events([beat]), .wait(0.2), .events(answer([smallLine]))]
    let result = await run(ScriptedTransport([.init(steps: steps)]))
    XCTAssertEqual(result.end, .finished, "0.6 s of waiting with comments, for a silence limit of 0.3 s")
  }

  func testStopClosesTheConnectionAndAppliesNothingMore() async {
    let transport = ScriptedTransport([.init(steps: [.events([opLine(smallLine)]), .wait(0.2), .events([opLine(smallLine)]), .hang])])
    let sink = RecordingSink()
    let client = AskClient(transport: transport, configuration: .quick, sink: sink)
    client.observers.add(sink)
    let task = Task { await client.run(sampleRequest()) }
    while sink.draws.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
    client.stop()
    let end = await task.value
    XCTAssertEqual(end, .stopped)
    try? await Task.sleep(nanoseconds: 300_000_000)
    XCTAssertEqual(sink.ids, ["o1"])
    XCTAssertEqual(transport.closed, 1, "closing the ask is closing the connection")
  }

  func testAPictureOverTheLimitsIsRefusedBeforeAnythingIsSent() async {
    for (name, png) in [("not a PNG", Data("nope".utf8)), ("2001 px", pngStub(width: 2001, height: 10)), ("over 3.7 MB", pngStub(padding: 3_800_000))] {
      let transport = ScriptedTransport([.init(steps: [.events(answer([]))])])
      let result = await run(transport, request: sampleRequest(png: png))
      guard case .failed(.invalidRequest) = result.end else { XCTFail("\(name): \(result.end)"); continue }
      XCTAssertTrue(transport.requests.isEmpty, name)
    }
  }

  // MARK: The request

  func testTheRequestIsAChatCompletion() async throws {
    let history = [AskConversation.Turn(question: "first?", answer: #"{"k":"line","from":[1,1],"to":[2,2]}"#)]
    let transport = ScriptedTransport([.init(steps: [.events(answer([]))])])
    _ = await run(transport, request: sampleRequest(question: "and then?", history: history))
    let sent = try XCTUnwrap(transport.requests.first)
    XCTAssertEqual(sent.path, "v1/chat/completions")
    let json = try XCTUnwrap(sent.json)
    XCTAssertEqual(json["model"]?.string, "raven")
    XCTAssertEqual(json["stream"]?.bool, true)
    let messages = try XCTUnwrap(json["messages"]?.array)
    XCTAssertEqual(messages.count, 3)
    XCTAssertEqual(messages[0]["role"]?.string, "user")
    XCTAssertEqual(messages[0]["content"]?.string, "first?", "an earlier turn is text only: no picture")
    XCTAssertEqual(messages[1]["role"]?.string, "assistant")
    XCTAssertEqual(messages[1]["content"]?.string, #"{"k":"line","from":[1,1],"to":[2,2]}"#, "the answer as received")
    let newest = try XCTUnwrap(messages[2]["content"]?.array)
    XCTAssertEqual(newest[0]["type"]?.string, "text")
    XCTAssertEqual(newest[0]["text"]?.string, "and then?")
    XCTAssertEqual(newest[1]["type"]?.string, "image_url")
    XCTAssertEqual(newest[1]["image_url"]?["url"]?.string, "data:image/png;base64," + pngStub().base64EncodedString())
    let raven = try XCTUnwrap(json["raven"])
    XCTAssertEqual(raven["conversation"]?.string, "conv-1")
    XCTAssertEqual(raven["notebook"]?["id"]?.string, "nb")
    XCTAssertEqual(raven["page"]?["id"]?.string, "p1")
    XCTAssertEqual(raven["page"]?["paper"]?.string, "dark")
    XCTAssertEqual(raven["page"]?["number"]?.int, 2)
    XCTAssertEqual(raven["selection"]?["pixelsPerUnit"]?.double, 2)
    XCTAssertNil(raven["selection"]?["png"], "the picture is the message's image, once")
    XCTAssertEqual(raven["ink"]?["color"]?.string, "1F6FEB")
    XCTAssertEqual(raven["free"]?.array?.count, 1)
    var crowded = sampleRequest()
    crowded.raven.free = Array(repeating: WireRect(x: 1, y: 2, w: 3, h: 4), count: 9)
    XCTAssertEqual(AskRequest.Raven(conversation: "c", notebook: crowded.raven.notebook, page: crowded.raven.page, selection: crowded.raven.selection, free: crowded.raven.free, ink: crowded.raven.ink).free.count, 5, "at most 5")
  }
}
