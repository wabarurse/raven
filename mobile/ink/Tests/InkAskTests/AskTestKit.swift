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

func sampleRequest(question: String = "why?", history: [AskConversation.Turn] = [], png: Data = pngStub(), conversation: String = "conv-1") -> AskRequest {
  AskRequest(
    history: history, question: question, png: png,
    raven: .init(
      conversation: conversation, notebook: .init(id: "nb", title: "Physics"), page: .init(id: "p1", number: 2, count: 5, width: 612, height: 792, paper: "dark"),
      selection: .init(x: 10, y: 20, w: 100, h: 50, pixelsPerUnit: 2), card: .init(width: 360, usedHeight: 0), ink: .init(color: "1F6FEB", width: 2)))
}

/// One server-sent event: a chunk of the chat completion carrying `content` (which may be cut anywhere, inside a line).
func chunk(_ content: String, finish: String? = nil, extra: String = "") -> String {
  let encoded = String(decoding: (try? JSONEncoder().encode(content)) ?? Data(), as: UTF8.self)
  let reason = finish.map { "\"\($0)\"" } ?? "null"
  return #"data: {"id":"c","object":"chat.completion.chunk"\#(extra),"choices":[{"index":0,"delta":{"content":\#(encoded)},"finish_reason":\#(reason)}]}"# + "\n\n"
}

func bubbleChunk(_ name: String) -> String { chunk("", extra: #","raven":{"bubble":{"name":"\#(name)","desc":"draws"}}"#) }
func opLine(_ json: String) -> String { chunk(json + "\n") }
let beat = ": keep-alive\n\n"
let finishChunk = chunk("", finish: "stop")
let doneMark = "data: [DONE]\n\n"
let smallLine = #"{"k":"line","from":[10,10],"to":[100,100]}"#
func errorEvent(_ message: String) -> String { #"data: {"error":{"message":"\#(message)","type":"server_error"}}"# + "\n\n" }

func bytes(_ events: [String]) -> Data { Data(events.joined().utf8) }

/// A server that plays connections one after another: what each sends, and how it ends.
final class ScriptedTransport: AskTransport {
  enum Step {
    case data(Data)
    case events([String])
    case wait(TimeInterval)
    case hang
    case fail
  }

  struct Connection {
    var status = 200
    var steps: [Step] = []
    var refuse = false
  }

  private let lock = NSLock()
  private var queue: [Connection]
  private var requestList: [AskHTTPRequest] = []
  private var closedCount = 0

  init(_ connections: [Connection]) { queue = connections }

  var requests: [AskHTTPRequest] { lock.withLock { requestList } }
  /// Connections the client closed before the server was done.
  var closed: Int { lock.withLock { closedCount } }

  func stream(_ request: AskHTTPRequest) async throws -> AskHTTPStream {
    let next: Connection? = lock.withLock {
      requestList.append(request)
      return queue.isEmpty ? nil : queue.removeFirst()
    }
    guard let connection = next, !connection.refuse else { throw URLError(.cannotConnectToHost) }
    let body = AsyncThrowingStream<Data, Error> { continuation in
      let task = Task {
        for step in connection.steps {
          if Task.isCancelled { return }
          switch step {
          case .data(let d): continuation.yield(d)
          case .events(let e): continuation.yield(bytes(e))
          case .wait(let s): try? await Task.sleep(nanoseconds: UInt64(s * 1e9))
          case .hang: try? await Task.sleep(nanoseconds: 60_000_000_000)
          case .fail:
            continuation.finish(throwing: URLError(.networkConnectionLost))
            return
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { [weak self] reason in
        if case .cancelled = reason { self?.lock.withLock { self?.closedCount += 1 } }
        task.cancel()
      }
    }
    return AskHTTPStream(status: connection.status, body: body)
  }
}

extension AskHTTPRequest {
  var json: JSONValue? { JSONValue.parse(body) }
}

final class RecordingSink: AskDrawSink, AskClientObserver {
  var draws: [(id: String, op: AskOp)] = []
  var events: [AskEvent] = []

  func applyDraw(id: String, op: AskOp) -> Bool {
    draws.append((id, op))
    return true
  }

  func askClient(_ client: AskClient, didEmit event: AskEvent) { events.append(event) }

  var ids: [String] { draws.map(\.id) }
}

extension AskClientConfiguration {
  /// Fast enough for a test: waits of milliseconds.
  static var quick: AskClientConfiguration {
    var c = AskClientConfiguration()
    c.silenceTimeout = 0.3
    c.conflictRetries = 2
    c.conflictDelay = 0.02
    return c
  }
}

/// A card as the tests draw on it: 360 wide, as tall as an answer may grow.
let notebook = AskNotebook(page: AskPageInfo(id: PageID(), size: Vec2(AskCardMetrics.width, AskCardMetrics.maximumHeight)))

/// A page wide enough for the long lines the timing tests draw (a card is 360 wide).
let wideNotebook = AskNotebook(page: AskPageInfo(id: PageID(), size: Vec2(4000, AskCardMetrics.maximumHeight)))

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
