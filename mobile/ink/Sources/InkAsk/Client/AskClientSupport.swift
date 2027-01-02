import Foundation
import InkCore

/// How the client reaches the server and what it gives up on.
public struct AskClientConfiguration: Equatable {
  /// A stream that says nothing (not even a ping; the server pings every 10 s when quiet) for this long is dead. Silence with pings is
  /// not a failure: the first op of an answer often takes 4 to 24 s, and nothing else limits how long an answer may take.
  public var pingTimeout: TimeInterval = 30
  /// How often the draw results are sent back, in a batch.
  public var resultInterval: TimeInterval = 0.25
  /// The wait before a reconnect: `backoffInitial`, doubled at every failed attempt up to `backoffCap`.
  public var backoffInitial: TimeInterval = 0.5
  public var backoffCap: TimeInterval = 8
  /// Failed attempts in a row (no new line in between) before the ask is given up as unreachable.
  public var maximumFailedAttempts = 8
  /// After the last line, how long the client waits to send the results of the draws still unsent.
  public var finalFlushTimeout: TimeInterval = 3
  /// How long the pictures of a need may take (the server waits 15 s).
  public var needTimeout: TimeInterval = 12
  /// An ask holds at most this many ops; a later one is answered "invalid".
  public var maximumOps = 2000
  /// A request or a result body above this is refused by the server (413), so the client checks it first.
  public var maximumBodyBytes = 12 * 1024 * 1024
  /// The longest side of a picture sent, in pixels.
  public var maximumImageSide = 2000

  public init() {}

  func backoff(afterFailures failures: Int) -> TimeInterval {
    min(backoffCap, backoffInitial * pow(2, Double(max(failures, 0))))
  }
}

/// How an ask ended.
public enum AskEnd: Equatable {
  case finished
  /// The server ended it because the owner's cancel reached it.
  case cancelledByServer
  /// `stop()` or `cancel()` on this side.
  case stopped
  case failed(AskFailure)
}

public enum AskFailure: Error, Equatable {
  /// The request is over the limits: nothing was sent.
  case invalidRequest(String)
  /// The server refused it (400 invalid, 403 not the owner's device, 413 too large).
  case rejected(status: Int, message: String)
  /// The agent's own error line.
  case agent(String)
  /// The server no longer knows the ask (a restart; a 404 on resume): "the answer was lost". What was drawn so far is kept.
  case answerLost
  /// The connection kept failing.
  case unreachable
  /// The server kept answering that it cannot take the ask now (503: 20 questions waiting, or the plugin is stopping; 429), with its message.
  case unavailable(message: String)
}

/// Where the ask is, for the chat area: `working` from the moment the question is sent (connecting, or the agent thinking) until the first
/// op arrives (`isWaitingForFirstOp`; the answer's first op often takes 4 to 24 s), `queued` while another question is running.
public enum AskPhase: Equatable {
  case idle
  case working
  case queued(ahead: Int)
  case drawing
  case ended

  public var isWaitingForFirstOp: Bool {
    switch self {
    case .working, .queued: return true
    case .idle, .drawing, .ended: return false
    }
  }
}

/// What an observer is told as the answer comes in.
public enum AskEvent: Equatable {
  case phase(AskPhase)
  case connected
  case queued(ahead: Int)
  case started
  case text(String)
  /// A draw line was applied (or refused): what the agent will be told.
  case drew(DrawResult)
  case pageRequested(NeedRequest)
  case reconnecting(attempt: Int)
  case ended(AskEnd)
}

public protocol AskClientObserver: AnyObject {
  func askClient(_ client: AskClient, didEmit event: AskEvent)
}

/// Where the draw lines go: the draft drawing. Called on the main actor, once per draw id, in the order of the stream.
public protocol AskDrawSink: AnyObject {
  func applyDraw(id: String, op: AskOp) -> DrawResult
}

/// What the client asks the app for when the agent asks for pages: the pictures, of the notebook the ask was made in.
public struct PageNeed: Equatable {
  public var kind: NeedRequest.Kind
  public var pages: [Int]
  public var width: Int

  public init(kind: NeedRequest.Kind, pages: [Int], width: Int) {
    self.kind = kind
    self.pages = pages
    self.width = width
  }
}

/// Renders pages to pictures for the agent: one per page for `.page`, ONE numbered contact sheet (page 0) for `.overview`. PNG with an
/// opaque paper background, at most `width` pixels wide. Throws when a page does not exist. The client wraps it in a timeout.
public protocol PageImageProvider: AnyObject {
  func images(for need: PageNeed) async throws -> [PageImage]
}

/// The size of a PNG from its header, without decoding it.
enum PNGHeader {
  static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
    let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    guard data.count >= 24, Array(data.prefix(8)) == signature else { return nil }
    func word(_ at: Int) -> Int {
      data.subdata(in: (data.startIndex + at)..<(data.startIndex + at + 4)).reduce(0) { $0 << 8 | Int($1) }
    }
    guard String(decoding: data.subdata(in: (data.startIndex + 12)..<(data.startIndex + 16)), as: UTF8.self) == "IHDR" else { return nil }
    return (word(16), word(20))
  }
}
