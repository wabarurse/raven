import Foundation
import InkCore

/// The background worker of the pictures: takes notebooks off the queue in order and has the worker make their pictures, at a gentle pace, when the
/// conditions allow. One loop at a time, a low-priority task; it starts when something is queued and ends when the queue is empty.
///
/// Nothing here is remembered across launches except two small facts (`PictureStateStore`): when the fill-up last finished (or how far it got) and that a
/// server lacked the routes. Anything else is asked of the server.
final class PicturePipeline {
  struct Pacing {
    /// After each picture sent, by kind of work.
    var perPicture: [PicturePriority: TimeInterval] = [.backfill: 1.0, .afterPush: 0.1, .requested: 0]
    /// After each notebook looked at (the list request costs too).
    var perNotebook: [PicturePriority: TimeInterval] = [.backfill: 0.3, .afterPush: 0, .requested: 0]
    /// How often the conditions are looked at again while they say no.
    var conditionsPoll: TimeInterval = 15
    /// How long the fill-up and the fresh pictures wait when the owner is writing.
    var writingWait: TimeInterval = 5
    /// A server without the routes is asked again after this.
    var unsupportedFor: TimeInterval = 24 * 3600
    /// The fill-up runs again (looking for what the server lost) after this.
    var passEvery: TimeInterval = 7 * 24 * 3600

    static let standard = Pacing()
  }

  private let library: NotebookLibrary
  private let worker: PictureWorker
  private let conditions: PictureConditions
  private let state: PictureStateStore
  private let pacing: Pacing
  private let now: () -> Date
  private let sleeper: (TimeInterval) async -> Void
  private let lock = NSLock()
  private var queue = PictureQueue()
  private var loop: Task<Void, Never>?
  /// This launch started (or resumed) the fill-up: only then does an empty queue mean the pass is finished.
  private var passRunning = false

  init(
    library: NotebookLibrary, worker: PictureWorker, conditions: PictureConditions, state: PictureStateStore, pacing: Pacing = .standard,
    now: @escaping () -> Date = Date.init, sleeper: @escaping (TimeInterval) async -> Void
  ) {
    self.library = library
    self.worker = worker
    self.conditions = conditions
    self.state = state
    self.pacing = pacing
    self.now = now
    self.sleeper = sleeper
  }

  var isSupported: Bool { (state.unsupportedUntil ?? .distantPast) <= now() }

  // MARK: Asking for work

  /// A notebook was pushed (or somebody wants its pictures): queued, and the loop started.
  func enqueue(_ notebook: UUID, priority: PicturePriority) {
    guard isSupported, let record = library.record(notebook), PicturePlanner.isCandidate(record) else { return }
    lock.lock()
    queue.enqueue(notebook, priority: priority, rank: record.editedAt, now: now())
    lock.unlock()
    start()
  }

  /// Starts the slow fill-up when it is due: never run, unfinished (resumes below where it got to), or last finished long ago.
  func startBackfillIfDue() {
    guard isSupported else { return }
    let today = now()
    var pass = state.pass
    if let finished = pass?.completedAt {
      guard today.timeIntervalSince(finished) >= pacing.passEvery else { return }
      pass = nil
    }
    let resumeBelow = pass?.verifiedAbove
    if pass == nil { state.pass = PicturePass(startedAt: today) }
    lock.lock()
    passRunning = true
    for record in library.allRecords where PicturePlanner.isCandidate(record) && (resumeBelow.map { record.editedAt <= $0 } ?? true) {
      queue.enqueue(record.id, priority: .backfill, rank: record.editedAt, now: today)
    }
    let empty = queue.isEmpty
    lock.unlock()
    if empty { finishPass() } else { start() }
  }

  /// Whether anything is queued or running (tests wait on `idle()`).
  var isBusy: Bool { lock.lock(); defer { lock.unlock() }; return loop != nil }

  /// Waits for the loop to end (tests).
  func idle() async { let task = currentLoop(); await task?.value }

  private func currentLoop() -> Task<Void, Never>? { lock.lock(); defer { lock.unlock() }; return loop }

  /// Stops everything queued (the server lacks the routes, the app ends the session).
  func cancelAll() {
    lock.lock()
    queue.removeAll()
    let task = loop
    lock.unlock()
    task?.cancel()
  }

  // MARK: The loop

  private func start() {
    lock.lock()
    defer { lock.unlock() }
    guard loop == nil else { return }
    loop = Task.detached(priority: .background) { [self] in await run() }
  }

  private func run() async {
    while !Task.isCancelled {
      let step = takeNext()
      guard case .work(let entry) = step else {
        if case .finished = step { finishPass(); return }
        // Waiting: for a retry's time (a long sleep: nothing to look at before), or for the conditions (Wi-Fi, the owner resting: look again soon).
        if case .wait(let seconds) = step { await sleeper(seconds) }
        continue
      }
      let outcome = await worker.process(entry.notebook, priority: entry.priority, pace: pacing.perPicture[entry.priority] ?? 0)
      handle(outcome, for: entry)
      await sleeper(pacing.perNotebook[entry.priority] ?? 0)
    }
    lock.lock(); loop = nil; lock.unlock()
  }

  private enum Step {
    case work(PictureQueue.Entry)
    case wait(TimeInterval)
    /// Nothing queued: the loop ends (and is free to start again).
    case finished
  }

  private func takeNext() -> Step {
    lock.lock()
    defer { lock.unlock() }
    let today = now()
    if let entry = queue.next(now: today, allowed: { conditions.allows($0) }) { return .work(entry) }
    guard let due = queue.earliestDue else { loop = nil; return .finished }
    let untilDue = due.timeIntervalSince(today)
    return .wait(untilDue > 0 ? min(untilDue, 300) : pacing.conditionsPoll)
  }

  private func handle(_ outcome: PictureWorker.Outcome, for entry: PictureQueue.Entry) {
    lock.lock()
    switch outcome {
    case .done, .notOnServer, .refused:
      queue.finished(entry.notebook)
    case .retryLater:
      queue.failed(entry, now: now())
    case .interrupted:
      // The owner began writing: the rest waits a little; nothing is counted against it.
      queue.postpone(entry, until: now().addingTimeInterval(pacing.writingWait))
    case .unsupported:
      queue.removeAll()
      state.unsupportedUntil = now().addingTimeInterval(pacing.unsupportedFor)
    }
    let newest = queue.newestWaitingBackfill
    lock.unlock()
    if entry.priority == .backfill, case .done = outcome { advancePass(to: newest) }
    if entry.priority == .backfill, case .notOnServer = outcome { advancePass(to: newest) }
  }

  // MARK: The fill-up's memory

  private func advancePass(to newestWaiting: Date?) {
    guard var pass = state.pass, pass.completedAt == nil, let newestWaiting else { return }
    pass.verifiedAbove = newestWaiting
    state.pass = pass
  }

  private func finishPass() {
    lock.lock()
    let waiting = queue.hasBackfill
    let running = passRunning
    lock.unlock()
    guard running, !waiting, isSupported, var pass = state.pass, pass.completedAt == nil else { return }
    pass.completedAt = now()
    state.pass = pass
    lock.lock(); passRunning = false; lock.unlock()
  }
}
