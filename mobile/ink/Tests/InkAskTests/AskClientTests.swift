import XCTest
import InkCore
@testable import InkAsk

@MainActor
final class AskClientTests: XCTestCase {
  private func run(_ transport: ScriptedTransport, configuration: AskClientConfiguration = .quick, pages: PageImageProvider? = nil,
                   request: AskRequest = makeRequest()) async -> (end: AskEnd, sink: RecordingSink, client: AskClient) {
    let sink = RecordingSink()
    let client = AskClient(transport: transport, configuration: configuration, sink: sink, pageImages: pages)
    client.observers.add(sink)
    let end = await client.run(request)
    return (end, sink, client)
  }

  private func connection(_ steps: ScriptedTransport.Step...) -> ScriptedTransport.Connection { .init(steps: steps) }

  // MARK: The stream

  func testALineIsDecodedWhateverByteTheChunksEndOn() async {
    let text = "héllo 😀 日本 ±√"
    let payload = bytes([line(1, "start"), drawLine(2, "d1", #"{"k":"text","x":1,"y":2,"size":12,"text":"\#(text)"}"#), drawLine(3, "d2", smallLine), line(4, "done")])
    var cuts = Array(0...payload.count)
    cuts.append(-1)
    for cut in cuts {
      let steps: [ScriptedTransport.Step] = cut < 0
        ? payload.map { .data(Data([$0])) }
        : [.data(payload.prefix(cut)), .data(payload.dropFirst(cut))]
      let result = await run(ScriptedTransport([.init(steps: steps)]))
      XCTAssertEqual(result.end, .finished, "cut \(cut)")
      XCTAssertEqual(result.sink.ids, ["d1", "d2"], "cut \(cut)")
      guard case .text(let spec) = result.sink.draws.first?.op.shape else { return XCTFail("cut \(cut): not text") }
      XCTAssertEqual(spec.text, text, "cut \(cut)")
    }
  }

  func testGarbageUnknownTypesAndUnknownFieldsAreIgnored() async {
    let transport = ScriptedTransport([connection(.lines([
      "not json at all", "[1,2,3]", "", "{}", #"{"t":"draw"}"#, #"{"n":1,"t":"start","future":{"a":1}}"#,
      #"{"n":2,"t":"hologram","x":1}"#, #"{"t":"ping"}"#, String(repeating: "x", count: 200_000),
      drawLine(3, "d1", smallLine), #"{"n":4,"t":"draw","id":"d2"}"#, #"{"n":5,"t":"done","extra":true}"#,
    ]))])
    let result = await run(transport)
    XCTAssertEqual(result.end, .finished)
    XCTAssertEqual(result.sink.ids, ["d1"])
    XCTAssertEqual(transport.streamRequests.count, 1, "an unknown line still counts: no hole, no reconnect")
  }

  func testTerminalLines() async {
    let error = await run(ScriptedTransport([connection(.lines([line(1, "start"), line(2, "error", #""message":"boom""#)]))]))
    XCTAssertEqual(error.end, .failed(.agent("boom")))
    let cancelled = await run(ScriptedTransport([connection(.lines([line(1, "done", #""cancelled":true"#)]))]))
    XCTAssertEqual(cancelled.end, .cancelledByServer)
    let events = await run(ScriptedTransport([connection(.lines([line(1, "queued", #""ahead":2"#), line(2, "start"), line(3, "text", #""text":"hi""#), line(4, "done")]))]))
    XCTAssertEqual(events.sink.events, [.phase(.working), .connected, .phase(.queued(ahead: 2)), .phase(.working), .phase(.drawing), .text("hi"), .phase(.ended), .ended(.finished)])
  }

  // MARK: Reconnecting

  func testResumeAfterADropNeverAppliesALineOrADrawTwice() async {
    let transport = ScriptedTransport([
      connection(.lines([line(1, "start"), drawLine(2, "d1", smallLine), drawLine(3, "d2", smallLine)]), .fail),
      connection(.lines([drawLine(2, "d1", smallLine), drawLine(3, "d2", smallLine), drawLine(4, "d3", smallLine), line(5, "done")])),
    ])
    let result = await run(transport)
    XCTAssertEqual(result.end, .finished)
    XCTAssertEqual(result.sink.ids, ["d1", "d2", "d3"])
    XCTAssertEqual(transport.streamRequests.map(\.method), [.post, .get])
    XCTAssertEqual(transport.streamRequests[1].path, "v1/ask/ask-1")
    XCTAssertEqual(transport.streamRequests[1].query, ["after": "3"])
  }

  func testOnceTheServerAcceptedTheAskEveryDropIsResumedWithAGetAndAnUnansweredPostIsRepeated() async {
    let transport = ScriptedTransport([
      .init(refuse: true),
      connection(.fail),
      connection(.lines([line(1, "start")])),
      connection(.lines([line(2, "done")])),
    ])
    let result = await run(transport)
    XCTAssertEqual(result.end, .finished)
    XCTAssertEqual(transport.streamRequests.map(\.method), [.post, .post, .get, .get])
    XCTAssertEqual(transport.streamRequests[1].body, transport.streamRequests[0].body, "the same ask, the same id")
    XCTAssertEqual(transport.streamRequests.map(\.query), [[:], [:], ["after": "0"], ["after": "1"]], "after=0 when nothing came yet: that is where an error line is found")
  }

  func testTheSameDrawIDUnderANewLineNumberIsDrawnOnce() async {
    let result = await run(ScriptedTransport([connection(.lines([drawLine(1, "d1", smallLine), drawLine(2, "d1", smallLine), drawLine(3, "d2", smallLine), line(4, "done")]))]))
    XCTAssertEqual(result.sink.ids, ["d1", "d2"])
  }

  func testAHoleInTheLineNumbersIsResumedOnceThenAccepted() async {
    let filled = ScriptedTransport([
      connection(.lines([line(1, "start"), drawLine(2, "d1", smallLine), drawLine(4, "d3", smallLine)])),
      connection(.lines([drawLine(3, "d2", smallLine), drawLine(4, "d3", smallLine), line(5, "done")])),
    ])
    let a = await run(filled)
    XCTAssertEqual(a.sink.ids, ["d1", "d2", "d3"], "the missing line came with the resume, in order")
    XCTAssertEqual(filled.streamRequests[1].query, ["after": "2"])

    let stuck = ScriptedTransport([
      connection(.lines([line(1, "start"), drawLine(2, "d1", smallLine), drawLine(4, "d3", smallLine)])),
      connection(.lines([drawLine(4, "d3", smallLine), line(5, "done")])),
    ])
    let b = await run(stuck)
    XCTAssertEqual(b.end, .finished, "a server that really has no line 3 does not loop the client")
    XCTAssertEqual(b.sink.ids, ["d1", "d3"])
    XCTAssertEqual(stuck.streamRequests.count, 2)
  }

  func testMissingPingsMeanADeadConnection() async {
    var configuration = AskClientConfiguration.quick
    configuration.pingTimeout = 0.15
    let transport = ScriptedTransport([
      connection(.lines([line(1, "start")]), .hang),
      connection(.lines([drawLine(2, "d1", smallLine), line(3, "done")])),
    ])
    let result = await run(transport, configuration: configuration)
    XCTAssertEqual(result.end, .finished)
    XCTAssertEqual(transport.streamRequests.map(\.method), [.post, .get])
    XCTAssertEqual(result.sink.ids, ["d1"])
  }

  func testALongSilenceWithPingsIsNotAFailureAndTheClientSaysItIsWorking() async {
    var steps: [ScriptedTransport.Step] = [.lines([line(1, "start")])]
    for _ in 0..<12 { steps += [.wait(0.1), .lines([#"{"t":"ping"}"#])] }
    steps.append(.lines([drawLine(2, "d1", smallLine), line(3, "done")]))
    let transport = ScriptedTransport([.init(steps: steps)])
    let sink = RecordingSink()
    let client = AskClient(transport: transport, configuration: .quick, sink: sink)
    client.observers.add(sink)
    XCTAssertEqual(client.phase, .idle)
    let end = await client.run(makeRequest())
    XCTAssertEqual(end, .finished)
    XCTAssertEqual(transport.streamRequests.count, 1, "four times the ping timeout of quiet, one connection")
    XCTAssertFalse(sink.events.contains { if case .reconnecting = $0 { return true } else { return false } })
    let phases = sink.events.compactMap { event -> AskPhase? in if case .phase(let p) = event { return p } else { return nil } }
    XCTAssertEqual(phases, [.working, .drawing, .ended])
    XCTAssertTrue(AskPhase.working.isWaitingForFirstOp)
    XCTAssertTrue(AskPhase.queued(ahead: 1).isWaitingForFirstOp)
    XCTAssertFalse(AskPhase.drawing.isWaitingForFirstOp)
  }

  func testRefusalsAndGivingUp() async {
    for status in [400, 403, 413, 418] {
      let transport = ScriptedTransport([.init(status: status, steps: [.data(Data(#"{"error":"nope \#(status)"}"#.utf8))])])
      let result = await run(transport)
      XCTAssertEqual(result.end, .failed(.rejected(status: status, message: "nope \(status)")))
      XCTAssertEqual(transport.streamRequests.count, 1, "\(status) is not retried")
    }
    let full = ScriptedTransport((0...5).map { _ in .init(status: 503, steps: [.data(Data(#"{"error":"20 questions are waiting"}"#.utf8))]) })
    let waiting = await run(full)
    XCTAssertEqual(waiting.end, .failed(.unavailable(message: "20 questions are waiting")), "tried again for a moment, then the server's own words")
    XCTAssertEqual(full.streamRequests.count, 3)
    let busy = ScriptedTransport([.init(status: 503), .init(status: 429), connection(.lines([line(1, "done")]))])
    let recovered = await run(busy)
    XCTAssertEqual(recovered.end, .finished)
    XCTAssertEqual(busy.streamRequests.count, 3)

    let reloading = ScriptedTransport([connection(.lines([line(1, "start")]), .fail), .init(status: 503), .init(status: 502), .init(status: 502), connection(.lines([line(2, "done")]))])
    let resumed = await run(reloading)
    XCTAssertEqual(resumed.end, .finished, "an accepted ask outlives a plugin reload: the short limit is for the question only")

    let down = ScriptedTransport([])
    let gone = await run(down)
    XCTAssertEqual(gone.end, .failed(.unreachable))
    XCTAssertEqual(down.streamRequests.count, 3)
    let asleep = ScriptedTransport([.init(stalls: true), connection(.lines([line(1, "done")]))])
    let woken = await run(asleep)
    XCTAssertEqual(woken.end, .finished, "a server that does not even answer is tried again, not waited for")

    let lost = ScriptedTransport([connection(.lines([line(1, "start"), drawLine(2, "d1", smallLine)]), .fail), .init(status: 404)])
    let afterRestart = await run(lost)
    XCTAssertEqual(afterRestart.end, .failed(.answerLost))
    XCTAssertEqual(afterRestart.sink.ids, ["d1"], "what was drawn so far is still there")
  }

  // MARK: Results and needs

  func testDrawResultsGoBackInBatches() async {
    let drawn = (1...20).map { drawLine($0, "d\($0)", smallLine) }
    let transport = ScriptedTransport([connection(.lines(drawn), .wait(0.2), .lines([line(21, "done")]))])
    let sink = RecordingSink()
    sink.failing = ["d7"]
    let client = AskClient(transport: transport, configuration: .quick, sink: sink)
    _ = await client.run(makeRequest())
    let batches = transport.sent(to: "/result")
    XCTAssertTrue((1...4).contains(batches.count), "\(batches.count) posts for 20 draws")
    let results = batches.flatMap { $0.json?["draws"]?.array ?? [] }
    XCTAssertEqual(results.compactMap { $0["id"]?.string }, (1...20).map { "d\($0)" })
    XCTAssertEqual(results[6]["ok"]?.bool, false)
    XCTAssertEqual(results[6]["error"]?.string, "outside")
    XCTAssertEqual(results[0]["bounds"]?["w"]?.double, 3)
  }

  func testAFailedResultPostIsSentAgainWithTheNextBatch() async {
    let transport = ScriptedTransport([connection(.lines([drawLine(1, "d1", smallLine)]), .wait(0.2), .lines([drawLine(2, "d2", smallLine)]), .wait(0.2), .lines([line(3, "done")]))])
    let calls = Counter()
    transport.sendStatus = { _ in calls.next() == 1 ? 500 : 204 }
    _ = await run(transport)
    let ids = transport.sent(to: "/result").flatMap { $0.json?["draws"]?.array ?? [] }.compactMap { $0["id"]?.string }
    XCTAssertEqual(ids, ["d1", "d1", "d2"])
  }

  func testANeedIsAnsweredOnceWithPicturesWithinTheLimits() async {
    let pages = FakePages()
    pages.result = .success([PageImage(page: 3, png: pngStub(width: 600, height: 800), width: 600, height: 800, unitsWidth: 612, unitsHeight: 792, free: [WireRect(x: 1, y: 2, w: 3, h: 4)])])
    let fields = #""id":"n1","kind":"page","pages":[3,3,4,5,6,7],"width":5000"#
    let transport = ScriptedTransport([connection(.lines([line(1, "need", fields), line(2, "need", fields)]), .wait(0.25), .lines([line(3, "done")]))])
    let result = await run(transport, pages: pages)
    XCTAssertEqual(result.end, .finished)
    XCTAssertEqual(pages.requests, [PageNeed(kind: .page, pages: [3, 4, 5, 6], width: 2000, maximumPNGBytes: 2_347_008)])
    let replies = transport.sent(to: "/result")
    XCTAssertEqual(replies.count, 1)
    let image = replies[0].json?["images"]?.array?.first
    XCTAssertEqual(replies[0].json?["ok"]?.bool, true)
    XCTAssertEqual(replies[0].json?["id"]?.string, "n1")
    XCTAssertEqual(image?["page"]?.int, 3)
    XCTAssertEqual(image?["unitsHeight"]?.double, 792)
    XCTAssertEqual(image?["free"]?.array?.count, 1)
    XCTAssertEqual(image?["png"]?.string.flatMap { Data(base64Encoded: $0) }, pngStub(width: 600, height: 800))
  }

  func testANeedThatCannotBeMetIsAnsweredNotOk() async {
    struct Missing: Error {}
    let slow = FakePages()
    slow.delay = 2
    slow.result = .success([PageImage(page: 1, png: pngStub(), width: 100, height: 100, unitsWidth: 1, unitsHeight: 1)])
    let broken = FakePages()
    broken.result = .failure(Missing())
    let huge = FakePages()
    huge.result = .success([PageImage(page: 1, png: pngStub(width: 2001, height: 10), width: 2001, height: 10, unitsWidth: 1, unitsHeight: 1)])
    let cases: [(String, PageImageProvider?)] = [("slow", slow), ("throws", broken), ("too big", huge), ("no provider", nil)]
    for (name, provider) in cases {
      let need = line(1, "need", #""id":"n1","kind":"overview","pages":[1,2],"width":800"#)
      let transport = ScriptedTransport([connection(.lines([need]), .wait(0.6), .lines([line(2, "done")]))])
      _ = await run(transport, pages: provider)
      let reply = transport.sent(to: "/result").first?.json
      XCTAssertEqual(reply?["ok"]?.bool, false, name)
      XCTAssertNotNil(reply?["error"]?.string, name)
    }
  }

  func testAPictureIsScaledDownUntilItFitsOrGivenUp() async throws {
    let tried = Tried()
    // 4 bytes a pixel of a square page: 16 MB at 2000 px.
    let png = try await AskPicture.fit(longSide: 3000) { side in
      XCTAssertFalse(Thread.isMainThread)
      tried.add(side)
      return pngStub(width: side, height: side, padding: side * side * 4)
    }
    XCTAssertLessThanOrEqual(png.count, AskPicture.maximumPNGBytes)
    XCTAssertEqual(tried.sides.first, 2000)
    XCTAssertEqual(tried.sides.count, 2, "the size of the first says how small the second must be")
    XCTAssertGreaterThan(tried.sides[1], 850)
    do {
      _ = try await AskPicture.fit(longSide: 2000, maximumBytes: 1000) { pngStub(width: $0, height: 10, padding: 5000) }
      XCTFail("never small enough")
    } catch { XCTAssertTrue(error is AskPicture.DoesNotFit) }
  }

  // MARK: Ending on this side

  func testStopAppliesNothingMoreAndCancelTellsTheServer() async {
    let burst = connection(.lines([drawLine(1, "d1", smallLine), drawLine(2, "d2", smallLine), drawLine(3, "d3", smallLine)]), .hang)
    let transport = ScriptedTransport([burst])
    let sink = RecordingSink()
    let client = AskClient(transport: transport, configuration: .quick, sink: sink)
    let stopper = StopOnFirstDraw(client: client)
    client.observers.add(stopper)
    client.observers.add(sink)
    let end = await client.run(makeRequest())
    XCTAssertEqual(end, .stopped)
    XCTAssertEqual(sink.ids, ["d1"], "the lines of the same chunk after the stop are not applied")
    XCTAssertTrue(transport.sent(to: "/cancel").isEmpty, "stop() alone does not tell the server")

    let second = ScriptedTransport([connection(.lines([drawLine(1, "d1", smallLine)]), .hang)])
    let other = AskClient(transport: second, configuration: .quick, sink: RecordingSink())
    let task = Task { await other.run(makeRequest()) }
    while other.lastAppliedLine == 0 { await Task.yield() }
    await other.cancel()
    let otherEnd = await task.value
    XCTAssertEqual(otherEnd, .stopped)
    XCTAssertEqual(second.sent(to: "/cancel").count, 1)
    XCTAssertEqual(second.sent(to: "/cancel").first?.path, "v1/ask/ask-1/cancel")
  }

  func testTheOutcomeIsPosted() async {
    let transport = ScriptedTransport([connection(.lines([line(1, "done")]))])
    let client = AskClient(transport: transport, configuration: .quick, sink: RecordingSink())
    _ = await client.run(makeRequest())
    let sent = await client.sendOutcome(kept: true)
    XCTAssertTrue(sent)
    XCTAssertEqual(transport.sent(to: "/outcome").first?.json?["kept"]?.bool, true)
  }

  func testARequestOverTheLimitsIsNotSent() async {
    let cases: [(String, Data)] = [
      ("picture too wide", pngStub(width: 2001, height: 10)),
      ("picture too tall", pngStub(width: 10, height: 2500)),
      ("not a PNG", Data("hello".utf8)),
      ("picture over 5 MB of base64", pngStub(padding: AskPicture.maximumPNGBytes)),
    ]
    for (name, png) in cases {
      let transport = ScriptedTransport([])
      let result = await run(transport, request: makeRequest(png: png))
      guard case .failed(.invalidRequest) = result.end else { XCTFail("\(name): \(result.end)"); continue }
      XCTAssertTrue(transport.streamRequests.isEmpty, name)
    }
  }
}

@MainActor
private final class StopOnFirstDraw: AskClientObserver {
  let client: AskClient
  init(client: AskClient) { self.client = client }

  nonisolated func askClient(_ client: AskClient, didEmit event: AskEvent) {
    if case .drew = event { MainActor.assumeIsolated { self.client.stop() } }
  }
}

private final class Tried: @unchecked Sendable {
  private let lock = NSLock()
  private var list: [Int] = []
  var sides: [Int] { lock.withLock { list } }
  func add(_ side: Int) { lock.withLock { list.append(side) } }
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  func next() -> Int { lock.withLock { value += 1; return value } }
}
