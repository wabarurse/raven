import Foundation
import InkCore

/// What `PictureSyncService.ensureOnServer` found. None of these is an error for the caller: an ask goes ahead whatever this says (the text tells the reader
/// which pages have no picture).
public enum EnsureOutcome: Equatable {
  /// The notebook is on the server and every page that has ink has its picture there.
  case ready
  /// The notebook is on the server; `missing` pages have no picture (not drawn, refused, or the time ran out while they were sent).
  case partial(missing: Int)
  /// The notebook's push did not go through (offline, off the tailnet, the server has no ink notebooks): `reason` is the sync status's words.
  case notSynced(reason: String)
  /// This server has no page pictures (an older one): the notebook is there, pictures will not be.
  case noPictures
  /// The time limit ran out.
  case timedOut
}

/// Page pictures: the ravenink side of docs/mcp.md. After a sync has pushed a notebook, its pages' pictures (drawn as the owner sees them) go to the server
/// so that a reader of the MCP server can look at handwriting; the library's old notebooks fill up slowly in the background. The sync itself knows nothing
/// of this: it reports what it pushed (`SyncRunObserver`) and is done; a failed or slow picture never touches the sync's status.
///
///   SyncCoordinator --(syncDidFinish)--> PictureSyncService --> PicturePipeline (queue, pace, conditions) --> PictureWorker (list, draw, check the hash, send)
///
/// The app supplies the three outside things: `PictureServer` (the API), `PageRendering` (the engine's renderer on a background queue) and
/// `PictureConditions` (is the owner writing, is this Wi-Fi).
public final class PictureSyncService: SyncRunObserver {
  private let library: NotebookLibrary
  private let pipeline: PicturePipeline
  private let worker: PictureWorker
  private let runner: SyncRunning?
  private let sleeper: (TimeInterval) async -> Void

  public convenience init(
    library: NotebookLibrary, server: PictureServer, renderer: PageRendering, conditions: PictureConditions, state: PictureStateStore,
    syncRunner: SyncRunning?
  ) {
    self.init(library: library, server: server, renderer: renderer, conditions: conditions, state: state, syncRunner: syncRunner, now: Date.init, pacing: .standard) {
      try? await Task.sleep(nanoseconds: UInt64(max($0, 0) * 1_000_000_000))
    }
  }

  init(
    library: NotebookLibrary, server: PictureServer, renderer: PageRendering, conditions: PictureConditions, state: PictureStateStore,
    syncRunner: SyncRunning?, now: @escaping () -> Date, pacing: PicturePipeline.Pacing, sleeper: @escaping (TimeInterval) async -> Void
  ) {
    self.library = library
    runner = syncRunner
    self.sleeper = sleeper
    worker = PictureWorker(library: library, server: server, renderer: renderer, conditions: conditions, sleeper: sleeper)
    pipeline = PicturePipeline(library: library, worker: worker, conditions: conditions, state: state, pacing: pacing, now: now, sleeper: sleeper)
  }

  // MARK: After the sync

  public func syncDidFinish(_ coordinator: SyncCoordinator, report: SyncReport) { syncDidFinish(report) }

  func syncDidFinish(_ report: SyncReport) {
    for notebook in report.pushedNotebooks { pipeline.enqueue(notebook, priority: .afterPush) }
    pipeline.startBackfillIfDue()
  }

  /// Waits until the background loop has nothing left (tests).
  func idle() async { await pipeline.idle() }

  /// Stops what is queued (the app is going away, or the address was changed).
  public func stop() { pipeline.cancelAll() }

  // MARK: The hook for the ask

  /// "Make sure this notebook and its pictures are on the server now": the notebook is pushed (a sync that starts now, so that what was saved before this call
  /// is in it), then the pictures of its pages are made and sent, ahead of everything else, whatever the owner is doing and whatever the network is. Never
  /// throws and never takes longer than `limit` seconds (the caller's time; what was not done stays for the background work). Save the notebook first
  /// (`NotebookScreenModel.close()` commits and saves): only what is on disk is pushed and drawn.
  public func ensureOnServer(_ notebook: UUID, within limit: TimeInterval) async -> EnsureOutcome {
    let outcome = await withTimeLimit(limit) { [self] in await ensure(notebook) }
    return outcome ?? .timedOut
  }

  private func ensure(_ notebook: UUID) async -> EnsureOutcome {
    if let runner {
      let status = await runner.syncAndWait()
      switch status {
      case .idle: break
      default: return .notSynced(reason: status.summary)
      }
    }
    guard pipeline.isSupported else { return .noPictures }
    var missing = 0
    for _ in 0..<2 {
      let outcome = await worker.process(notebook, priority: .requested, pace: 0)
      switch outcome {
      case .done(_, _, let failed):
        missing = failed
        if missing == 0 { return .ready }
        return .partial(missing: missing)
      case .unsupported: return .noPictures
      case .notOnServer: return .notSynced(reason: "the server does not hold this notebook")
      case .retryLater(let why): return .notSynced(reason: why)
      case .interrupted: return .timedOut
      }
    }
    return .partial(missing: missing)
  }
}

/// Runs `work`; gives nil if `seconds` pass first (and cancels it). The work's result after that is dropped.
func withTimeLimit<T>(_ seconds: TimeInterval, _ work: @escaping () async -> T) async -> T? {
  await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
    let once = OnceResume(continuation)
    let job = Task { once.resume(await work()) }
    Task {
      try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
      if once.resume(nil) { job.cancel() }
    }
  }
}

private final class OnceResume<T> {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<T?, Never>?

  init(_ continuation: CheckedContinuation<T?, Never>) { self.continuation = continuation }

  @discardableResult
  func resume(_ value: T?) -> Bool {
    lock.lock()
    let c = continuation
    continuation = nil
    lock.unlock()
    guard let c else { return false }
    c.resume(returning: value)
    return true
  }
}
