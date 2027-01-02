import XCTest
import InkCore
@testable import InkAsk

/// The client over a real URLSession against scripts/fake-orca.ts (Bun, loopback, its own hard lifetime): what the scripted transport cannot prove,
/// bytes on a real socket, a connection really reset, the server's own answers. Skipped where there is no bun.
final class FakeOrcaTests: XCTestCase {
  private var process: Process?
  private var baseURL: URL?

  override func tearDown() {
    process?.terminate()
    process = nil
    super.tearDown()
  }

  private func bunPath() -> String? {
    let candidates = [ProcessInfo.processInfo.environment["BUN"], NSHomeDirectory() + "/.bun/bin/bun", "/opt/homebrew/bin/bun", "/usr/local/bin/bun"]
    return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  private func startServer(_ extra: [String] = []) throws {
    guard let bun = bunPath() else { throw XCTSkip("no bun") }
    let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/fake-orca.ts")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: bun)
    p.arguments = [script.path, "--speed", "0.02", "--ping-ms", "150", "--lifetime-ms", "90000"] + extra
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    try p.run()
    process = p
    var first = Data()
    let deadline = Date().addingTimeInterval(10)
    while !first.contains(0x0A), Date() < deadline { first.append(out.fileHandleForReading.availableData) }
    guard let json = JSONValue.parse(first), let url = json["url"]?.string.flatMap(URL.init(string:)) else { throw XCTSkip("the fake server did not start: \(String(decoding: first, as: UTF8.self))") }
    baseURL = url
  }

  private func debug(_ id: String) async -> JSONValue? {
    guard let url = baseURL?.appendingPathComponent("_debug/\(id)"), let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
    return JSONValue.parse(data)
  }

  @MainActor
  private func ask(_ question: String, id: String = UUID().uuidString.lowercased(), pages: PageImageProvider? = nil, stopAfterDraws: Int? = nil,
                   configuration: AskClientConfiguration = .quick) async throws -> (end: AskEnd, sink: RecordingSink, id: String) {
    let base = try XCTUnwrap(baseURL)
    var configuration = configuration
    configuration.pingTimeout = 2
    configuration.resultInterval = 0.05
    let sink = RecordingSink()
    let client = AskClient(transport: URLSessionAskTransport(baseURL: base), configuration: configuration, sink: sink, pageImages: pages)
    client.observers.add(sink)
    let stopper = Stopper(client: client, after: stopAfterDraws)
    client.observers.add(stopper)
    var request = makeRequest(id: id)
    request.question = question
    let end = await client.run(request)
    return (end, sink, id)
  }

  @MainActor
  func testAnAnswerThatArrivesInOneBurst() async throws {
    try startServer()
    let r = try await ask("explain [burst]")
    XCTAssertEqual(r.end, .finished)
    XCTAssertEqual(r.sink.ids, ["b1", "b2", "b3", "b4", "b5"])
    let recorded = await debug(r.id)
    XCTAssertEqual(recorded?["results"]?.array?.flatMap { $0["draws"]?.array ?? [] }.count, 5, "the results of all five are sent, even after the last line")
  }

  @MainActor
  func testADroppedConnectionIsResumedWithoutGapsOrRepeats() async throws {
    try startServer()
    let r = try await ask("explain [drop]")
    XCTAssertEqual(r.end, .finished)
    XCTAssertEqual(r.sink.ids, ["d1", "d2", "d3", "d4"])
    let resumes = await debug(r.id)?["resumes"]?.int
    XCTAssertGreaterThanOrEqual(resumes ?? 0, 1)
  }

  @MainActor
  func testARestartedPluginEndsTheAskWithItsErrorLineAndALostAskKeepsWhatWasDrawn() async throws {
    try startServer()
    let restarted = try await ask("[restart]")
    XCTAssertEqual(restarted.end, .failed(.agent("the plugin restarted while answering")))
    XCTAssertEqual(restarted.sink.ids, ["d1"])
    let lost = try await ask("[lost]")
    XCTAssertEqual(lost.end, .failed(.answerLost))
    XCTAssertEqual(lost.sink.ids, ["d1"])
    let failed = try await ask("[error]")
    XCTAssertEqual(failed.end, .failed(.agent("the agent ran out of budget")))
  }

  @MainActor
  func testRefusalsAndARetryableRefusal() async throws {
    try startServer()
    let refused = try await ask("[reject403]")
    XCTAssertEqual(refused.end, .failed(.rejected(status: 403, message: "rejected on purpose (403)")))
    var patient = AskClientConfiguration.quick
    patient.maximumFailedAttempts = 5
    let retried = try await ask("[unavailable] [burst]", configuration: patient)
    XCTAssertEqual(retried.end, .finished, "the 503s are retried with the same id")
    var impatient = AskClientConfiguration.quick
    impatient.maximumFailedAttempts = 1
    let gaveUp = try await ask("[unavailable]", configuration: impatient)
    XCTAssertEqual(gaveUp.end, .failed(.unavailable(message: "20 questions are waiting, try again in a moment")))
  }

  @MainActor
  func testGarbageUnknownOpsAndHostileValuesFromARealServer() async throws {
    try startServer(["--chunk-bytes", "7"])
    let r = try await ask("[garbage]")
    XCTAssertEqual(r.end, .finished)
    XCTAssertEqual(r.sink.ids, ["d1", "d2", "d3", "d4", "d5", "d6", "d7"])
    guard case .text(let spec) = r.sink.draws[3].op.shape else { return XCTFail() }
    XCTAssertEqual(spec.text, "héllo 😀 日本 ±√π", "seven bytes at a time, a character in two chunks")
    let notebook = TestNotebook()
    let draft = DraftDrawing(pages: notebook)
    let verdicts = withExtendedLifetime(notebook) { r.sink.draws.map { draft.applyDraw(id: $0.id, op: $0.op).error ?? "ok" } }
    XCTAssertEqual(verdicts, ["unsupported", "ok", "ok", "ok", "invalid", "invalid", "ok"])
  }

  @MainActor
  func testANeedIsAnsweredOverTheSameConnection() async throws {
    try startServer()
    let pages = FakePages()
    pages.result = .success([PageImage(page: 1, png: pngStub(width: 800, height: 1000), width: 800, height: 1000, unitsWidth: 612, unitsHeight: 792)])
    let r = try await ask("look at the last page [need]", pages: pages)
    XCTAssertEqual(r.end, .finished)
    XCTAssertEqual(pages.requests, [PageNeed(kind: .page, pages: [1], width: 800)])
    XCTAssertEqual(r.sink.ids, ["d1"])
    guard case .text(let spec) = r.sink.draws[0].op.shape else { return XCTFail() }
    XCTAssertEqual(spec.text, "I looked at the other page")
    let none = try await ask("[need]", pages: nil)
    guard case .text(let unavailable) = none.sink.draws[0].op.shape else { return XCTFail() }
    XCTAssertEqual(unavailable.text, "that page is not available")
  }

  @MainActor
  func testAQuietStartIsNotAFailureAndStoppingTellsTheServer() async throws {
    try startServer()
    let late = try await ask("[late]")
    XCTAssertEqual(late.end, .finished, "half a second of silence with pings, then a burst")
    XCTAssertEqual(late.sink.ids, ["l1", "l2"])
    let phases = late.sink.events.compactMap { event -> AskPhase? in if case .phase(let p) = event { return p } else { return nil } }
    XCTAssertEqual(phases, [.working, .drawing, .ended])

    let id = UUID().uuidString.lowercased()
    let stopped = try await ask("[long]", id: id, stopAfterDraws: 3)
    XCTAssertEqual(stopped.end, .stopped)
    XCTAssertEqual(stopped.sink.ids, ["l0", "l1", "l2"])
    let base = try XCTUnwrap(baseURL)
    let status = try await URLSessionAskTransport(baseURL: base).send(AskHTTPRequest(method: .post, path: "v1/ask/\(id)/cancel"))
    XCTAssertEqual(status, 202)
    let calls = await debug(id)?["cancelCalls"]?.int
    XCTAssertEqual(calls, 1)
  }
}

@MainActor
private final class Stopper: AskClientObserver {
  let client: AskClient
  let after: Int?
  var drawn = 0
  init(client: AskClient, after: Int?) {
    self.client = client
    self.after = after
  }

  nonisolated func askClient(_ client: AskClient, didEmit event: AskEvent) {
    guard case .drew = event else { return }
    MainActor.assumeIsolated {
      drawn += 1
      if let after, drawn >= after { self.client.stop() }
    }
  }
}
