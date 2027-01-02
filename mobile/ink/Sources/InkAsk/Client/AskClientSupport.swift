import Foundation
import InkCore

/// How the client reaches the server and what it gives up on.
public struct AskClientConfiguration: Equatable {
  /// A connection that says nothing (no answer to the request, or not even a ping; the server pings every 10 s when quiet) for this long is dead. Silence with pings is
  /// not a failure: the first op of an answer often takes 4 to 24 s, and nothing else limits how long an answer may take.
  public var pingTimeout: TimeInterval = 30
  /// How often the draw results are sent back, in a batch.
  public var resultInterval: TimeInterval = 0.25
  /// The wait before a reconnect: `backoffInitial`, doubled at every failed attempt up to `backoffCap`.
  public var backoffInitial: TimeInterval = 0.5
  public var backoffCap: TimeInterval = 8
  /// Failed attempts in a row (no new line in between) to get back to an answer before it is given up as unreachable: about 40 s.
  public var maximumFailedAttempts = 8
  /// The same for a question the server has not taken yet (unreachable, or a 503: its queue is full, the plugin is not set up): the owner is told after about 3.5 s.
  public var maximumFailedPosts = 3
  /// After the last line, how long the client waits to send the results of the draws still unsent.
  public var finalFlushTimeout: TimeInterval = 3
  /// How long the pictures of a need may take (the server waits 15 s).
  public var needTimeout: TimeInterval = 12
  /// An ask holds at most this many ops; a later one is answered "invalid".
  public var maximumOps = 2000
  /// A request or a result body above this is refused by the server (413), so the client checks it first.
  public var maximumBodyBytes = 12 * 1024 * 1024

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
  /// The server cannot take the ask now (503: its queue is full, or the plugin is not set up yet), with its reason, to be shown.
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

/// What the client asks the app for when the agent asks for pages. The numbers are those of the notebook as it was when the question was asked (`AskNotebook`).
public struct PageNeed: Equatable {
  public var kind: NeedRequest.Kind
  public var pages: [Int]
  public var width: Int
  /// The most a picture may weigh (several share one body): what to hand to `AskPicture.fit`.
  public var maximumPNGBytes: Int

  public init(kind: NeedRequest.Kind, pages: [Int], width: Int, maximumPNGBytes: Int = AskPicture.maximumPNGBytes) {
    self.kind = kind
    self.pages = pages
    self.width = width
    self.maximumPNGBytes = maximumPNGBytes
  }
}

/// Renders pages to pictures for the agent: one per page for `.page`, ONE numbered contact sheet (page 0) for `.overview`. PNG with an
/// opaque paper background, at most `width` pixels wide, made with `AskPicture.fit`. Throws when a page does not exist. Called off the main thread, for one
/// need at a time; it must end soon after its task is cancelled (the client's timeout can only ask for that).
public protocol PageImageProvider: AnyObject {
  func images(for need: PageNeed) async throws -> [PageImage]
}
