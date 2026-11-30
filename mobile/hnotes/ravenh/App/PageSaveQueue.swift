import Foundation

/// Serial saves per page. A flush includes in-flight writes and edits made
/// during those writes; failed pages stay dirty so an explicit retry cannot
/// lose them. Port of the deleted Capacitor app's src/hnotes/saveQueue.ts.
@MainActor
final class PageSaveQueue {
  private let save: (String) async throws -> Void
  private let delay: TimeInterval
  private let changed: (Bool) -> Void
  private let failed: (Error) -> Void

  private var dirty = Set<String>()
  private var timers: [String: Task<Void, Never>] = [:]
  private var running: [String: Task<Void, Error>] = [:]

  init(delay: TimeInterval, changed: @escaping (Bool) -> Void = { _ in }, failed: @escaping (Error) -> Void = { _ in },
       save: @escaping (String) async throws -> Void) {
    self.save = save
    self.delay = delay
    self.changed = changed
    self.failed = failed
  }

  var isPending: Bool { !dirty.isEmpty || !running.isEmpty }

  func schedule(_ id: String) {
    dirty.insert(id)
    timers[id]?.cancel()
    timers[id] = Task { [weak self, delay] in
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      guard !Task.isCancelled, let self else { return }
      self.timers[id] = nil
      do { try await self.flushPage(id) } catch { self.failed(error) }
    }
    changed(true)
  }

  func flushPage(_ id: String) async throws {
    timers[id]?.cancel()
    timers[id] = nil
    if let active = running[id] {
      try? await active.value
      if dirty.contains(id) { try await flushPage(id) }
      return
    }
    guard dirty.remove(id) != nil else { return }
    // The bookkeeping lives inside the task (the TS `.catch/.finally` chain):
    // anyone awaiting `running[id]` must observe the page already removed, or
    // a flush that wakes before us would spin on the finished task forever.
    let task = Task<Void, Error> { @MainActor [save] in
      defer {
        running[id] = nil
        changed(isPending)
      }
      do { try await save(id) } catch {
        dirty.insert(id)
        throw error
      }
    }
    running[id] = task
    try await task.value
    if dirty.contains(id) { try await flushPage(id) }
  }

  /// Flush everything; even when one page fails, every other in-flight save
  /// settles before this throws (the caller may tear the canvas down next).
  func flush() async throws {
    while isPending {
      let ids = Set(dirty).union(running.keys)
      var failure: Error?
      await withTaskGroup(of: Error?.self) { group in
        for id in ids {
          group.addTask { @MainActor in
            do { try await self.flushPage(id); return nil } catch { return error }
          }
        }
        for await error in group where error != nil { failure = failure ?? error }
      }
      if let failure { throw failure }
    }
  }

  func forget(_ id: String) {
    timers[id]?.cancel()
    timers[id] = nil
    dirty.remove(id)
    changed(isPending)
  }
}
