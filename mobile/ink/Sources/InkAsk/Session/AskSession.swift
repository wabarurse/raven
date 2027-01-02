import Foundation
import InkCore

/// Where the question bar is.
public enum AskStage: Equatable {
  /// The bar is away.
  case closed
  /// The bar is open and waits for a question.
  case composing
  /// Sent; the agent has not drawn anything yet (connecting, or thinking: 4 to 24 s is normal, not an error).
  case working
  /// Another question is running.
  case queued(ahead: Int)
  /// The answer is coming in.
  case drawing
  /// The answer is over. What was drawn waits for Keep or Clear.
  case answered
  /// It did not work. The question is still in the field: Try again sends it again.
  case failed(AskProblem)

  public var isRunning: Bool {
    switch self {
    case .working, .queued, .drawing: return true
    case .closed, .composing, .answered, .failed: return false
    }
  }
}

/// Everything the bar shows.
public struct AskSessionState: Equatable {
  public var stage = AskStage.closed
  public var question = ""
  /// The answer's rare text, one short line.
  public var textLine: String?
  /// Something was drawn and is not decided yet (Keep / Clear are on offer).
  public var hasDraft = false
  /// The connection dropped and the client is getting it back.
  public var reconnecting = false

  public var canSend: Bool {
    guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    switch stage {
    case .composing, .answered, .failed: return true
    case .closed, .working, .queued, .drawing: return false
    }
  }
}

@MainActor
public protocol AskSessionObserver: AnyObject {
  func askSession(_ session: AskSession, didChange state: AskSessionState)
}

/// What the session needs to make the request: the picture of the lassoed area and the page facts, taken when the question is sent.
@MainActor
public protocol AskRequestSource: AnyObject {
  func makeRequest(id: String, question: String) async throws -> AskRequest
}

/// Where the answers' ink lives until it is decided. Every ask gets a draft of its own, made when it is sent (it sees the notebook as it is then: the
/// page numbers of its draw lines mean those pages), and every draft stays until ONE Keep or Clear decides all of them.
@MainActor
public protocol AskDraftHost: AnyObject {
  /// A new draft for one ask: the draw lines of that ask go to it.
  func beginDraft() -> AskDrawSink
  /// A failed ask's draft goes (the ask is tried again).
  func discardDraft(_ draft: AskDrawSink)
  /// Something is drawn (or waiting to be drawn) in some draft.
  var draftHasInk: Bool { get }
  /// The owner keeps everything: into the notebook as ONE undo step. False when nothing was left.
  @discardableResult func keepDrafts() -> Bool
  func clearDrafts()
}

/// One question bar's life, from "Ask" in the lasso's menu to Keep, Clear or closing it: the state machine between the bar, the client that talks
/// to orca and the draft that holds the answer. It has no views and no network of its own (both come in through protocols and a client factory),
/// so the whole flow runs in a test on the Mac.
///
/// - `composing` → `send()` → `working` (or `queued`) → `drawing` → `answered`, or `failed(problem)`; a failed or answered ask can be followed up
///   (`send()` again): the earlier drawing stays and one Keep or Clear decides all of it.
/// - Closing the bar while the ask runs cancels it (the server is told) and clears the drafts; with a finished draft it clears it too.
///   A draft is never kept by anything but `keep()`.
/// - An ask that failed and is tried again first drops its own draft, so a retry does not draw on top of itself.
@MainActor
public final class AskSession: AskClientObserver {
  public typealias ClientFactory = @MainActor (_ sink: AskDrawSink) -> AskClient?

  public private(set) var state = AskSessionState()
  public let observers = ObserverList<AskSessionObserver>()

  private let requests: AskRequestSource
  private let drafts: AskDraftHost
  private let makeClient: ClientFactory
  private var run: Run?
  private var finished: [Run] = []
  private var generation = 0

  private final class Run {
    let client: AskClient
    let sink: AskDrawSink
    var task: Task<Void, Never>?
    init(client: AskClient, sink: AskDrawSink) {
      self.client = client
      self.sink = sink
    }
  }

  public init(requests: AskRequestSource, drafts: AskDraftHost, makeClient: @escaping ClientFactory) {
    self.requests = requests
    self.drafts = drafts
    self.makeClient = makeClient
  }

  // MARK: The bar

  /// "Ask" was picked: the bar opens (when it is already open nothing changes).
  public func open() {
    guard state.stage == .closed else { return }
    change { $0.stage = .composing }
  }

  public func setQuestion(_ text: String) {
    guard text != state.question else { return }
    change { $0.question = text }
  }

  /// The bar's close button, or the notebook going away: a running ask is cancelled, the draft (running or finished) is cleared, the bar goes.
  public func close() {
    guard state.stage != .closed else { return }
    endRun(cancelling: true)
    drafts.clearDrafts()
    tellOutcome(kept: false)
    change { $0 = AskSessionState() }
  }

  // MARK: Asking

  /// Sends the question in the field. The picture of the area is made off the main thread; the answer streams in through the client.
  public func send() {
    guard state.canSend else { return }
    let question = state.question.trimmingCharacters(in: .whitespacesAndNewlines)
    if case .failed = state.stage { retireFailedRun() }
    finished.append(contentsOf: run.map { [$0] } ?? [])
    let sink = drafts.beginDraft()
    guard let client = makeClient(sink) else {
      drafts.discardDraft(sink)
      change { $0.stage = .failed(.noAddress) }
      return
    }
    let run = Run(client: client, sink: sink)
    self.run = run
    generation += 1
    let mine = generation
    client.observers.add(self)
    change {
      $0.stage = .working
      $0.textLine = nil
      $0.reconnecting = false
    }
    run.task = Task { [weak self] in
      guard let self else { return }
      let request: AskRequest
      do {
        request = try await self.requests.makeRequest(id: UUID().uuidString.lowercased(), question: question)
      } catch {
        if self.generation == mine, !Task.isCancelled { self.fail(Self.problem(of: error), run: run) }
        return
      }
      guard self.generation == mine, !Task.isCancelled else { return }
      let end = await client.run(request)
      if self.generation == mine { self.ended(end, run: run) }
    }
  }

  private static func problem(of error: Error) -> AskProblem {
    if let known = error as? AskProblem { return known }
    if let failure = error as? AskFailure { return AskProblem(failure) }
    return .selection("couldn't picture that area")
  }

  private func ended(_ end: AskEnd, run ended: Run) {
    guard run === ended else { return }
    switch end {
    case .finished, .cancelledByServer:
      change {
        $0.stage = .answered
        $0.question = ""
        $0.hasDraft = drafts.draftHasInk
        $0.reconnecting = false
      }
    case .stopped:
      break
    case .failed(let failure):
      fail(AskProblem(failure), run: ended)
    }
  }

  private func fail(_ problem: AskProblem, run failed: Run) {
    guard run === failed else { return }
    change {
      $0.stage = .failed(problem)
      $0.hasDraft = drafts.draftHasInk
      $0.reconnecting = false
    }
  }

  /// A failed ask's own drawing comes off before the next attempt draws.
  private func retireFailedRun() {
    guard let failed = run else { return }
    drafts.discardDraft(failed.sink)
    finished.append(failed)
    run = nil
    change { $0.hasDraft = drafts.draftHasInk }
  }

  // MARK: Deciding

  /// Keep: everything received so far goes into the notebook as one undo step; the ask (if it still runs) is cancelled; the bar goes.
  public func keep() {
    guard state.stage != .closed, state.hasDraft || drafts.draftHasInk else { return }
    endRun(cancelling: true)
    drafts.keepDrafts()
    tellOutcome(kept: true)
    change { $0 = AskSessionState() }
  }

  /// Clear: the drawing is thrown away; the bar goes.
  public func clear() { close() }

  // MARK: The run

  private func endRun(cancelling: Bool) {
    generation += 1
    guard let current = run else { return }
    current.task?.cancel()
    current.client.stop()
    if cancelling, state.stage.isRunning {
      let client = current.client
      Task { await client.cancel() }
    }
    finished.append(current)
    run = nil
  }

  private func tellOutcome(kept: Bool) {
    let runs = finished
    finished = []
    for run in runs {
      let client = run.client
      Task { _ = await client.sendOutcome(kept: kept) }
    }
  }

  // MARK: The client's events

  public nonisolated func askClient(_ client: AskClient, didEmit event: AskEvent) {
    MainActor.assumeIsolated { self.handle(event, from: client) }
  }

  private func handle(_ event: AskEvent, from client: AskClient) {
    guard run?.client === client else { return }
    switch event {
    case .phase(let phase):
      switch phase {
      case .working: change { if $0.stage.isRunning { $0.stage = .working } }
      case .queued(let ahead): change { if $0.stage.isRunning { $0.stage = .queued(ahead: ahead) } }
      case .drawing: change { if $0.stage.isRunning { $0.stage = .drawing } }
      case .idle, .ended: break
      }
    case .text(let delta):
      change { $0.textLine = Self.append(delta, to: $0.textLine) }
    case .drew:
      let has = drafts.draftHasInk
      if has != state.hasDraft { change { $0.hasDraft = has } }
    case .reconnecting:
      change { $0.reconnecting = true }
    case .connected:
      if state.reconnecting { change { $0.reconnecting = false } }
    default:
      break
    }
  }

  /// The text line grows by what arrives, and stays one short line: the newest words.
  static func append(_ delta: String, to line: String?) -> String {
    let joined = ((line ?? "") + delta).replacingOccurrences(of: "\n", with: " ")
    let limit = 160
    return joined.count > limit ? "…" + String(joined.suffix(limit - 1)) : joined
  }

  private func change(_ edit: (inout AskSessionState) -> Void) {
    var next = state
    edit(&next)
    guard next != state else { return }
    state = next
    observers.notify { $0.askSession(self, didChange: next) }
  }
}
