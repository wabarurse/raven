import Foundation
import InkCore

/// What the client waits for and refuses.
public struct AskClientConfiguration: Equatable {
  /// A connection that sends nothing, not even a comment line (the server sends one every few seconds from the first), for this long is dead. The first op of an
  /// answer often takes 4 to 24 s: that is silence with comments, not a failure.
  public var silenceTimeout: TimeInterval = 30
  /// An ask holds at most this many ops; a later one is skipped.
  public var maximumOps = 2000
  /// An answer longer than this is cut off there (it is sent back with every follow-up, and the longest real one is a few hundred KB).
  public var maximumAnswerBytes = 4 * 1024 * 1024
  /// A request above this is refused by the server (413), so the client checks it first.
  public var maximumBodyBytes = 12 * 1024 * 1024
  /// The answer's text line (the rare words) is cut to this many characters.
  public var maximumTextLength = 160
  /// A 409 (this conversation is still answering the last question) took nothing, so it is asked again after `conflictDelay`, this many times, before the owner is told.
  public var conflictRetries = 4
  public var conflictDelay: TimeInterval = 1.5

  public init() {}
}

/// How an ask ended.
public enum AskEnd: Equatable {
  case finished
  /// `stop()`: the owner closed it, the connection is closed.
  case stopped
  case failed(AskFailure)
}

public enum AskFailure: Error, Equatable {
  /// The request is over the limits: nothing was sent.
  case invalidRequest(String)
  /// The server refused it with an HTTP status (400, 403 not this device, 409 this conversation is already answering, 413, 503 busy), with its words.
  case rejected(status: Int, message: String)
  /// The server's error inside the stream (it had accepted the question).
  case agent(String)
  /// The connection broke, or went silent, before the end. What was drawn stays; the question can be asked again.
  case dropped
  /// The server could not be reached.
  case unreachable
}

/// Where the ask is: `working` from the moment the question is sent (connecting, or the agent thinking) until the first op arrives (the first op often takes
/// 4 to 24 s), then `drawing`.
public enum AskPhase: Equatable {
  case idle
  case working
  case drawing
  case ended
}

/// What an observer is told as the answer comes in.
public enum AskEvent: Equatable {
  case phase(AskPhase)
  /// The agent the server picked for this question (the first chunk of the answer).
  case bubble(name: String, description: String?)
  /// An op was handed to the drawing (it may have refused it).
  case drew
  /// The answer's rare text, one short line (it replaces the one before).
  case text(String)
  case ended(AskEnd)
}

public protocol AskClientObserver: AnyObject {
  func askClient(_ client: AskClient, didEmit event: AskEvent)
}

/// Where the draw lines go: the draft drawing. Called on the main actor, in the order of the stream; an op it cannot use is skipped (false).
public protocol AskDrawSink: AnyObject {
  @discardableResult func applyDraw(id: String, op: AskOp) -> Bool
}
