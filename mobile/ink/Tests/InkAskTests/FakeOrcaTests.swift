import XCTest
import InkCore
@testable import InkAsk

/// The client over a real URLSession against scripts/fake-orca.ts (Bun, loopback, its own hard lifetime): what the scripted transport cannot prove, bytes on a real
/// socket cut at random places, a connection really reset, the server's own answers. Skipped where there is no bun.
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

  private func startServer(_ extra: [String] = [], speed: String = "0.02") throws {
    guard let bun = bunPath() else { throw XCTSkip("no bun") }
    let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/fake-orca.ts")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: bun)
    p.arguments = [script.path, "--speed", speed, "--heartbeat-ms", "100", "--lifetime-ms", "90000"] + extra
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

  @MainActor
  private func ask(_ question: String, conversation: String = UUID().uuidString.lowercased()) async throws -> (end: AskEnd, sink: RecordingSink, client: AskClient) {
    let base = try XCTUnwrap(baseURL)
    var configuration = AskClientConfiguration()
    configuration.silenceTimeout = 3
    configuration.conflictRetries = 1
    configuration.conflictDelay = 0.05
    let sink = RecordingSink()
    let client = AskClient(transport: URLSessionAskTransport(baseURL: base), configuration: configuration, sink: sink)
    client.observers.add(sink)
    let end = await client.run(sampleRequest(question: question, png: pngStub(width: 40, height: 30), conversation: conversation))
    return (end, sink, client)
  }

  @MainActor
  func testAnAnswerThatArrivesInOneBurstAndEveryOpIsDrawnOnce() async throws {
    try startServer()
    let r = try await ask("explain [burst]")
    XCTAssertEqual(r.end, .finished)
    XCTAssertEqual(r.sink.draws.count, 5)
    XCTAssertTrue(r.sink.events.contains(.bubble(name: "sage", description: "explains with a drawing")))
  }

  @MainActor
  func testTheStreamSurvivesBytesCutInsideCharactersAndBadLines() async throws {
    try startServer()
    let r = try await ask("explain [garbage]")
    XCTAssertEqual(r.end, .finished)
    XCTAssertTrue(r.sink.events.contains(.text("this line is not json, so it is the text line")))
    XCTAssertTrue(r.sink.draws.contains { if case .text(let t) = $0.op.shape { return t.text == "héllo 😀 日本 ±√π" } else { return false } }, "a multi-byte text arrives whole")
  }

  @MainActor
  func testADropBeforeTheEndKeepsWhatWasDrawnAndSaysSo() async throws {
    try startServer()
    let r = try await ask("explain [drop]")
    XCTAssertEqual(r.end, .failed(.dropped))
    XCTAssertEqual(r.sink.draws.count, 2)
  }

  @MainActor
  func testAnErrorInTheStreamAndTheHTTPErrors() async throws {
    try startServer()
    let error = try await ask("[error]")
    XCTAssertEqual(error.end, .failed(.agent("the agent ran out of budget")))
    for (code, words) in [(403, "rejected on purpose (403)"), (503, "rejected on purpose (503)")] {
      let r = try await ask("[reject\(code)]")
      XCTAssertEqual(r.end, .failed(.rejected(status: code, message: words)))
    }
    let moved = try await ask("[redirect]")
    XCTAssertEqual(moved.end, .failed(.rejected(status: 307, message: "")), "the picture goes to the address he set and nowhere else")
  }

  @MainActor
  func testAConversationAnswersOneQuestionAtATimeAndTheServerThreeAtOnce() async throws {
    try startServer(["--max-parallel", "2"], speed: "1")
    let base = try XCTUnwrap(baseURL)
    func start(_ conversation: String) -> (Task<AskEnd, Never>, RecordingSink, AskClient) {
      let sink = RecordingSink()
      let client = AskClient(transport: URLSessionAskTransport(baseURL: base), sink: sink)
      let request = sampleRequest(question: "[late]", png: pngStub(width: 40, height: 30), conversation: conversation)
      return (Task { await client.run(request) }, sink, client)
    }
    let first = start("a")
    try await Task.sleep(nanoseconds: 400_000_000)
    let again = try await ask("[draw]", conversation: "a")
    XCTAssertEqual(again.end, .failed(.rejected(status: 409, message: "still answering the last one")), "asked again a few times, then told")
    let second = start("b")
    try await Task.sleep(nanoseconds: 400_000_000)
    let third = try await ask("[draw]", conversation: "c")
    guard case .failed(.rejected(let status, _)) = third.end else { return XCTFail("\(third.end)") }
    XCTAssertEqual(status, 503)
    first.2.stop()
    second.2.stop()
    _ = await first.0.value
    _ = await second.0.value
  }
}
