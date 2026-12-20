import Foundation

/// Coarse sync status for the footer pill: port of
/// the former TypeScript engine's `statusStore.ts`. Also how far a pull has got
/// ("syncing… 24/126") and when the last one finished ("synced · 2m ago").
struct SyncSnapshot: Equatable {
  enum Status: String { case idle, pulling, pushing, pending, error }
  /// Why the last run ended in `.error`: the server rejected our api token
  /// (a server that still enforces one), did not answer (this phone is not on
  /// the tailnet) or anything else (5xx: the next run retries).
  enum ErrorKind: String { case token, unreachable, other }
  struct Progress: Equatable { var done: Int; var total: Int }

  var status: Status = .pending
  var errorKind: ErrorKind?
  /// Items applied / items this pull knows about; nil when nothing is in flight.
  var progress: Progress?
  /// When the last sync completed without error.
  var lastSyncedAt: Date?

  var busy: Bool { status == .pulling || status == .pushing }

  /// The wording every sync pill shows for the current error, or nil when there is none.
  var errorLabel: String? {
    switch errorKind {
    case .token: return "api token rejected"
    case .unreachable: return ApiAuth.unreachableMessage
    case .other: return "sync failed"
    case nil: return nil
    }
  }
}

/// Thread-safe holder; the sync engine writes from its actor, the app model
/// mirrors every change onto the main actor through `onChange`.
final class SyncStatusStore: @unchecked Sendable {
  private let lock = NSLock()
  private var value = SyncSnapshot()
  private var listener: (@Sendable (SyncSnapshot) -> Void)?

  var snapshot: SyncSnapshot {
    lock.lock(); defer { lock.unlock() }
    return value
  }

  func onChange(_ listener: @escaping @Sendable (SyncSnapshot) -> Void) {
    lock.lock()
    self.listener = listener
    lock.unlock()
  }

  private func update(_ change: (inout SyncSnapshot) -> Void) {
    lock.lock()
    let before = value
    change(&value)
    let after = value
    let listener = self.listener
    lock.unlock()
    if after != before { listener?(after) }
  }

  func set(_ status: SyncSnapshot.Status, _ kind: SyncSnapshot.ErrorKind? = nil) {
    update { value in
      value.status = status
      value.errorKind = status == .error ? kind ?? .other : nil
      // A run that ended (either way) has no progress left to report.
      if status != .pulling && status != .pushing { value.progress = nil }
    }
  }

  func setProgress(_ done: Int, _ total: Int) {
    update { $0.progress = SyncSnapshot.Progress(done: done, total: total) }
  }

  func markSynced(at date: Date = Date()) {
    update { $0.lastSyncedAt = date }
  }
}
