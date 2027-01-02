import Foundation

/// The notebooks waiting for their pictures, in the order they are worked on: the most urgent kind first (somebody waits, then a fresh push, then the
/// slow fill-up), newest edit first within a kind, the earlier ask first among equals. A notebook is in it once. A notebook that failed comes back
/// after a wait that grows (30 s, 2 min, 8 min, ... 6 h); a notebook that is done leaves it. Pure value logic: no threads, no clock of its own.
struct PictureQueue {
  struct Entry: Equatable {
    var notebook: UUID
    var priority: PicturePriority
    /// When the notebook was last edited (newest first).
    var rank: Date
    var notBefore: Date
    var sequence: Int
  }

  private(set) var entries: [UUID: Entry] = [:]
  private var failures: [UUID: Int] = [:]
  private var counter = 0

  static let firstRetry: TimeInterval = 30
  static let longestRetry: TimeInterval = 6 * 3600

  var isEmpty: Bool { entries.isEmpty }
  var count: Int { entries.count }

  func contains(_ notebook: UUID) -> Bool { entries[notebook] != nil }

  /// Adds a notebook (or raises its priority; a lower one never lowers it). A notebook waiting for a retry stays waiting unless `priority` is more urgent.
  mutating func enqueue(_ notebook: UUID, priority: PicturePriority, rank: Date, now: Date) {
    counter += 1
    if var existing = entries[notebook] {
      if priority > existing.priority {
        existing.priority = priority
        existing.notBefore = now
      }
      existing.rank = max(existing.rank, rank)
      entries[notebook] = existing
    } else {
      entries[notebook] = Entry(notebook: notebook, priority: priority, rank: rank, notBefore: now, sequence: counter)
    }
  }

  /// Takes the next notebook that is due and `allowed`, or nil.
  mutating func next(now: Date, allowed: (PicturePriority) -> Bool) -> Entry? {
    let due = entries.values.filter { $0.notBefore <= now && allowed($0.priority) }
    guard let best = due.min(by: Self.before) else { return nil }
    entries[best.notebook] = nil
    return best
  }

  private static func before(_ a: Entry, _ b: Entry) -> Bool {
    if a.priority != b.priority { return a.priority > b.priority }
    if a.rank != b.rank { return a.rank > b.rank }
    return a.sequence < b.sequence
  }

  /// The notebook is done (or gone): no more retries to remember.
  mutating func finished(_ notebook: UUID) { failures[notebook] = nil }

  /// The notebook's work failed: it waits, and waits longer each time.
  mutating func failed(_ entry: Entry, now: Date) {
    let n = (failures[entry.notebook] ?? 0) + 1
    failures[entry.notebook] = n
    var again = entry
    again.notBefore = now.addingTimeInterval(Self.delay(afterFailures: n))
    entries[entry.notebook] = entries[entry.notebook] ?? again
  }

  /// The notebook is put back for a while without counting as a failure (the owner is writing).
  mutating func postpone(_ entry: Entry, until date: Date) {
    var again = entry
    again.notBefore = date
    entries[entry.notebook] = entries[entry.notebook] ?? again
  }

  static func delay(afterFailures n: Int) -> TimeInterval { min(firstRetry * pow(4, Double(max(n - 1, 0))), longestRetry) }

  /// The moment the first waiting notebook is due (nil: none waits).
  var earliestDue: Date? { entries.values.map { $0.notBefore }.min() }

  mutating func removeAll() { entries.removeAll(); failures.removeAll() }

  /// The newest edit among the slow fill-up's notebooks still waiting (the fill-up goes newest first: everything edited later is done).
  var newestWaitingBackfill: Date? { entries.values.filter { $0.priority == .backfill }.map { $0.rank }.max() }
  var hasBackfill: Bool { entries.values.contains { $0.priority == .backfill } }
}
