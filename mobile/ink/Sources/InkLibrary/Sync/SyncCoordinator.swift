import Foundation
import InkCore

public enum SyncStatus: Equatable {
  /// No server to talk to (an address that is no URL, or a test run without a test server).
  case disabled(String)
  case idle(lastSync: Date?)
  case syncing
  case offline(String)
  case serverUnsupported
  case failed(String)

  public var summary: String {
    switch self {
    case .disabled(let why): return "sync is off: \(why)"
    case .idle(let last): return last.map { "synced " + Self.relative($0) } ?? "not synced yet"
    case .syncing: return "syncing…"
    case .offline: return SyncText.unreachable
    case .serverUnsupported: return "this server has no ink notebooks yet"
    case .failed(let why): return "sync failed: \(why)"
    }
  }

  private static func relative(_ date: Date) -> String {
    let seconds = max(Int(Date().timeIntervalSince(date)), 0)
    if seconds < 60 { return "just now" }
    if seconds < 3600 { return "\(seconds / 60) min ago" }
    if seconds < 86_400 { return "\(seconds / 3600) h ago" }
    return "\(seconds / 86_400) d ago"
  }

  /// A problem the owner can fix in settings or that needs the server.
  public var isProblem: Bool {
    switch self {
    case .serverUnsupported, .failed, .offline: return true
    default: return false
    }
  }
}

/// Told after each sync that went through (pull and push), with what it did. The page pictures are sent from here: after the push, never inside it.
public protocol SyncRunObserver: AnyObject {
  func syncDidFinish(_ coordinator: SyncCoordinator, report: SyncReport)
}

/// Something that can run a sync and say how it ended (the coordinator; a stand-in in tests).
public protocol SyncRunning: AnyObject {
  func syncAndWait() async -> SyncStatus
}

public protocol SyncStatusObserver: AnyObject {
  func syncStatusDidChange(_ coordinator: SyncCoordinator)
}

/// When the sync runs, and what it reports: after local changes settle (a few seconds), when the app comes to the front, on "sync now", and a
/// little later again when something is still unsent. One run at a time. The screens watch the status; none of them calls the network.
public final class SyncCoordinator: NotebookLibraryObserver, SyncSettingsObserver, SyncRunning {
  public private(set) var status: SyncStatus
  /// Conflicts the owner has not dismissed.
  public private(set) var notices: [SyncNotice] = []
  public private(set) var lastReport: SyncReport?
  public let observers = ObserverList<SyncStatusObserver>()
  public let runObservers = ObserverList<SyncRunObserver>()

  private let library: NotebookLibrary
  private let settings: SyncSettings
  private let engineFactory: () -> SyncEngine
  private let quietPeriod: TimeInterval
  private let retryPeriod: TimeInterval
  private let queue = DispatchQueue.main
  private var running = false
  private var scheduled: DispatchWorkItem?
  private var lastSync: Date?
  private var enabled = true
  /// Callers of `syncAndWait` whose run is the one in progress, and those who asked while another was in progress (they get the next one).
  private var waiters: [CheckedContinuation<SyncStatus, Never>] = []
  private var nextWaiters: [CheckedContinuation<SyncStatus, Never>] = []

  public init(library: NotebookLibrary, settings: SyncSettings, engine: @escaping () -> SyncEngine, quietPeriod: TimeInterval = 4, retryPeriod: TimeInterval = 30) {
    self.library = library
    self.settings = settings
    engineFactory = engine
    self.quietPeriod = quietPeriod
    self.retryPeriod = retryPeriod
    status = settings.isSyncAvailable ? .idle(lastSync: nil) : .disabled(settings.isTestRun ? "test run" : "no server address")
    library.observers.add(self)
    settings.observers.add(self)
  }

  /// Turns the automatic runs off (a test that drives `syncNow` itself).
  public func setAutomatic(_ on: Bool) {
    enabled = on
    if !on { scheduled?.cancel(); scheduled = nil }
  }

  /// Runs a sync now (settings' "sync now", the app coming to the front). A run in progress is not doubled.
  public func syncNow() {
    scheduled?.cancel()
    scheduled = nil
    guard !running else { return }
    guard settings.isSyncAvailable else { set(.disabled(settings.isTestRun ? "test run" : "no server address")); return }
    running = true
    set(.syncing)
    let engine = engineFactory()
    Task.detached { [weak self] in
      do {
        let report = try await engine.sync()
        self?.finish(.success(report))
      } catch {
        self?.finish(.failure(error))
      }
    }
  }

  /// Runs a sync that STARTS after this call (one already in progress is waited for, then another runs) and says how it ended. What was saved before the call is in it.
  public func syncAndWait() async -> SyncStatus {
    await withCheckedContinuation { continuation in
      queue.async { [self] in
        guard settings.isSyncAvailable else { continuation.resume(returning: status); return }
        if running { nextWaiters.append(continuation); return }
        waiters.append(continuation)
        syncNow()
      }
    }
  }

  /// Runs a sync after the quiet period (local changes keep pushing it back a little: one run for a burst of edits).
  public func requestSync(after delay: TimeInterval? = nil) {
    guard enabled, settings.isSyncAvailable, !running else { return }
    scheduled?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.syncNow() }
    scheduled = work
    queue.asyncAfter(deadline: .now() + (delay ?? quietPeriod), execute: work)
  }

  public func dismissNotice(_ id: UUID) {
    notices.removeAll { $0.id == id }
    notify()
  }

  public func dismissAllNotices() {
    notices.removeAll()
    notify()
  }

  private func finish(_ result: Result<SyncReport, Error>) {
    queue.async { [self] in
      running = false
      switch result {
      case .success(let report):
        lastSync = Date()
        lastReport = report
        notices.append(contentsOf: report.notices)
        set(.idle(lastSync: lastSync))
        // Still unsent (a notebook that was open, a copy just made): try again later.
        if library.hasUnsynced { requestSync(after: report.copiesMade > 0 ? quietPeriod : retryPeriod) }
        if report.deferred > 0 { requestSync(after: retryPeriod) }
        runObservers.notify { $0.syncDidFinish(self, report: report) }
      case .failure(let error):
        switch error as? ApiFailure {
        case .serverLacksInkNotebooks?: set(.serverUnsupported)
        case .offline(let why)?: set(.offline(why)); requestSync(after: retryPeriod * 2)
        case .some(let failure): set(.failed(failure.description))
        case nil: set(.failed("\(error)"))
        }
      }
      let done = waiters
      waiters = []
      for waiter in done { waiter.resume(returning: status) }
      if !nextWaiters.isEmpty {
        waiters = nextWaiters
        nextWaiters = []
        syncNow()
      }
    }
  }

  private func set(_ new: SyncStatus) {
    status = new
    notify()
  }

  private func notify() { observers.notify { $0.syncStatusDidChange(self) } }

  // MARK: Observing

  public func libraryDidChange(_ library: NotebookLibrary) {
    guard !running, library.hasUnsynced else { return }
    requestSync()
  }

  public func syncSettingsDidChange(_ settings: SyncSettings) {
    if !settings.isSyncAvailable { set(.disabled("no server address")) } else if case .disabled = status { set(.idle(lastSync: lastSync)) }
    // A new address: try at once.
    requestSync(after: 0.5)
  }
}
