import XCTest
import InkCore
@testable import InkAsk

/// A PNG that is only a header (the client reads its size and nothing else), `padding` bytes long after it.
func pngStub(width: Int = 100, height: Int = 100, padding: Int = 0) -> Data {
  func be(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
  var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + be(13) + Array("IHDR".utf8) + be(width) + be(height) + [8, 6, 0, 0, 0]
  bytes += [UInt8](repeating: 0, count: padding)
  return Data(bytes)
}

func makeRequest(id: String = "ask-1", png: Data = pngStub()) -> AskRequest {
  AskRequest(
    id: id, question: "why?", notebook: .init(id: "nb", title: "Physics"),
    page: .init(id: "p1", number: 2, count: 5, width: 612, height: 792),
    selection: .init(x: 10, y: 20, w: 100, h: 50, png: png, pixelsPerUnit: 2),
    free: [WireRect(x: 0, y: 0, w: 100, h: 100)], ink: .init(color: "1F6FEB", width: 2))
}

func line(_ n: Int, _ t: String, _ fields: String = "") -> String {
  #"{"n":\#(n),"t":"\#(t)"\#(fields.isEmpty ? "" : "," + fields)}"#
}

func drawLine(_ n: Int, _ id: String, _ op: String) -> String { line(n, "draw", #""id":"\#(id)","op":\#(op)"#) }

let smallLine = #"{"k":"line","from":[10,10],"to":[100,100]}"#

func bytes(_ lines: [String]) -> Data { Data((lines.joined(separator: "\n") + "\n").utf8) }

/// A server that plays connections one after another: what each sends, and how it ends.
final class ScriptedTransport: AskTransport {
  enum Step {
    case data(Data)
    case lines([String])
    case wait(TimeInterval)
    case hang
    case fail
  }

  struct Connection {
    var status = 200
    var steps: [Step] = []
    var refuse = false
    var stalls = false
  }

  private let lock = NSLock()
  private var queue: [Connection]
  private var streams: [AskHTTPRequest] = []
  private var sends: [AskHTTPRequest] = []
  var sendStatus: @Sendable (AskHTTPRequest) -> Int = { _ in 204 }

  init(_ connections: [Connection]) { queue = connections }

  var streamRequests: [AskHTTPRequest] { lock.withLock { streams } }
  var sent: [AskHTTPRequest] { lock.withLock { sends } }

  func sent(to path: String) -> [AskHTTPRequest] { sent.filter { $0.path.hasSuffix(path) } }

  func stream(_ request: AskHTTPRequest) async throws -> AskHTTPStream {
    let next: Connection? = lock.withLock {
      streams.append(request)
      return queue.isEmpty ? nil : queue.removeFirst()
    }
    guard let connection = next, !connection.refuse else { throw URLError(.cannotConnectToHost) }
    if connection.stalls { try await Task.sleep(nanoseconds: 60_000_000_000) }
    let body = AsyncThrowingStream<Data, Error> { continuation in
      let task = Task {
        for step in connection.steps {
          if Task.isCancelled { return }
          switch step {
          case .data(let d): continuation.yield(d)
          case .lines(let l): continuation.yield(bytes(l))
          case .wait(let s): try? await Task.sleep(nanoseconds: UInt64(s * 1e9))
          case .hang: try? await Task.sleep(nanoseconds: 60_000_000_000)
          case .fail:
            continuation.finish(throwing: URLError(.networkConnectionLost))
            return
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
    return AskHTTPStream(status: connection.status, body: body)
  }

  func send(_ request: AskHTTPRequest) async throws -> Int {
    lock.withLock { sends.append(request) }
    return sendStatus(request)
  }
}

extension AskHTTPRequest {
  var json: JSONValue? { body.flatMap(JSONValue.parse) }
}

final class RecordingSink: AskDrawSink, AskClientObserver {
  var draws: [(id: String, op: AskOp)] = []
  var events: [AskEvent] = []
  var failing: Set<String> = []

  func applyDraw(id: String, op: AskOp) -> DrawResult {
    draws.append((id, op))
    return failing.contains(id) ? .failed(id: id, .outside) : .drawn(id: id, bounds: WireRect(x: 1, y: 2, w: 3, h: 4))
  }

  func askClient(_ client: AskClient, didEmit event: AskEvent) { events.append(event) }

  var ids: [String] { draws.map(\.id) }
}

final class FakePages: PageImageProvider {
  var requests: [PageNeed] = []
  var delay: TimeInterval = 0
  var result: Result<[PageImage], Error> = .success([])

  func images(for need: PageNeed) async throws -> [PageImage] {
    requests.append(need)
    if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
    return try result.get()
  }
}

extension AskClientConfiguration {
  /// Fast enough for a test: waits of milliseconds.
  static var quick: AskClientConfiguration {
    var c = AskClientConfiguration()
    c.pingTimeout = 0.3
    c.resultInterval = 0.02
    c.backoffInitial = 0.01
    c.backoffCap = 0.04
    c.needTimeout = 0.3
    c.maximumFailedAttempts = 3
    c.maximumFailedPosts = 2
    return c
  }
}

let notebook = AskNotebook(pages: [Vec2(612, 792), Vec2(612, 792), Vec2(300, 300)].map { AskPageInfo(id: PageID(), size: $0) }, askedPage: 2)

final class ManualClock: PlaybackClock {
  var now: TimeInterval = 1000
}

func decodeOp(_ json: String) -> AskOp { AskOp(json: JSONValue.parse(Data(json.utf8)) ?? .null) }

struct SplitMix: RandomNumberGenerator {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E3779B97F4A7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
    z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
    return z ^ (z >> 31)
  }
}
