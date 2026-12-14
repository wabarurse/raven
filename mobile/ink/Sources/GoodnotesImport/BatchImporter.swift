import Foundation
import InkLibrary

/// What became of one file of a batch.
public struct BatchItem: Equatable {
  public enum Outcome: Equatable {
    /// A new notebook is in the library.
    case imported(GoodnotesImportSummary, notebook: UUID)
    /// The library already had this document's notebook (the id is derived from the Goodnotes document's): nothing was added.
    case alreadyInLibrary(GoodnotesImportSummary, notebook: UUID)
    /// The file could not be imported; why, in words.
    case failed(String)
    /// The batch was cancelled before this file was started.
    case cancelled
  }

  public var name: String
  public var outcome: Outcome

  public init(name: String, outcome: Outcome) {
    self.name = name
    self.outcome = outcome
  }

  /// The notebook to open for this file, if it has one.
  public var notebook: UUID? {
    switch outcome {
    case .imported(_, let id), .alreadyInLibrary(_, let id): return id
    case .failed, .cancelled: return nil
    }
  }

  /// What else the owner should know about this file (pages from the Goodnotes trash, the converter's page notes), shown under its line.
  public var details: [String] {
    guard let s = summary else { return [] }
    var out: [String] = []
    if s.removedPages > 0 { out.append("\(s.removedPages) page\(s.removedPages == 1 ? "" : "s") from the Goodnotes trash left out") }
    out += s.notes.filter { !$0.hasPrefix("This file was imported before") }
    return out
  }

  public var summary: GoodnotesImportSummary? {
    switch outcome {
    case .imported(let s, _), .alreadyInLibrary(let s, _): return s
    case .failed, .cancelled: return nil
    }
  }

  /// One line for the result list: "5 pages, 5003 strokes, 3 pictures; 2 records not imported" / "already in library" / the failure.
  public var line: String {
    func counts(_ s: GoodnotesImportSummary) -> String {
      var parts = ["\(s.pages) page\(s.pages == 1 ? "" : "s")", "\(s.strokes) stroke\(s.strokes == 1 ? "" : "s")"]
      if s.images > 0 { parts.append("\(s.images) picture\(s.images == 1 ? "" : "s")") }
      var text = parts.joined(separator: ", ")
      if s.leftOutRecords > 0 { text += "; \(s.leftOutRecords) record\(s.leftOutRecords == 1 ? "" : "s") not imported" }
      return text
    }
    switch outcome {
    case .imported(let s, _): return counts(s)
    case .alreadyInLibrary(let s, _): return "already in library (\(counts(s)))"
    case .failed(let why): return "failed: \(why)"
    case .cancelled: return "not imported (cancelled)"
    }
  }
}

/// The state of a running batch: which file it is on, out of how many known so far (files added while it runs count).
public struct BatchProgress: Equatable {
  public var current: Int
  public var total: Int
  public var name: String
  /// Cancel was asked: the batch stops after this file.
  public var cancelling: Bool

  public init(current: Int, total: Int, name: String, cancelling: Bool) {
    self.current = current
    self.total = total
    self.name = name
    self.cancelling = cancelling
  }

  public var text: String { "\(current) of \(total): \(name)" }
}

/// Imports a queue of `.goodnotes` files one after another: each file is prepared (read, converted, written), put into the library, and let go before the next is
/// started, so one file is in memory at a time. A failure, a record that is not understood or a duplicate in one file never stops the others. Files can be added while
/// it runs (the owner's Files / AirDrop "open in" hands several over, one call each); `cancel` stops it after the file in hand, keeping what is finished.
///
/// Thread rules: `enqueue` and `cancel` may be called from any thread. `run` is called on one background thread at a time (the caller starts it when `enqueue` says so).
/// What touches the library (`adopt`) is the caller's closure, so the app can do it on the main thread.
public final class BatchImporter {
  public typealias Prepare = (URL) throws -> PreparedImport
  public typealias Adopt = (PreparedImport) throws -> AdoptOutcome

  private let prepare: Prepare
  private let adopt: Adopt
  /// Called for a file the batch will not read (cancelled before it was started): the app removes its Files Inbox copy there.
  private let discard: (URL) -> Void
  private let lock = NSLock()
  private var queue: [URL] = []
  private var running = false
  private var cancelled = false
  /// Files started or finished in this run, for "3 of 12".
  private var started = 0
  private var known = 0

  public init(prepare: @escaping Prepare = { try LibraryImporter.prepare($0) }, adopt: @escaping Adopt, discard: @escaping (URL) -> Void = { _ in }) {
    self.prepare = prepare
    self.adopt = adopt
    self.discard = discard
  }

  /// Adds files to the queue. True when no run is going: the caller must start `run` (on a background thread). False when a run is going and will take them.
  public func enqueue(_ urls: [URL]) -> Bool {
    lock.lock(); defer { lock.unlock() }
    queue += urls
    known += urls.count
    if running { return false }
    running = true
    cancelled = false
    started = 0
    known = queue.count
    return true
  }

  /// Stops after the file in hand; the files not started come back as `cancelled`.
  public func cancel() {
    lock.lock()
    cancelled = true
    lock.unlock()
  }

  public var isCancelling: Bool {
    lock.lock(); defer { lock.unlock() }
    return cancelled
  }

  /// Works through the queue until it is empty (or cancelled) and returns what became of every file. `progress` is called before each file.
  public func run(progress: (BatchProgress) -> Void = { _ in }) -> [BatchItem] {
    var items: [BatchItem] = []
    while true {
      lock.lock()
      if queue.isEmpty || cancelled {
        let rest = queue
        queue = []
        running = false
        let wasCancelled = cancelled
        lock.unlock()
        if wasCancelled {
          rest.forEach(discard)
          items += rest.map { BatchItem(name: Self.name(of: $0), outcome: .cancelled) }
        }
        return items
      }
      let url = queue.removeFirst()
      started += 1
      let step = BatchProgress(current: started, total: max(known, started), name: Self.name(of: url), cancelling: false)
      lock.unlock()
      progress(step)
      // (One file at a time: everything of this file is released when the pool drains.)
      autoreleasepool { items.append(importOne(url)) }
    }
  }

  private func importOne(_ url: URL) -> BatchItem {
    let name = Self.name(of: url)
    let prepared: PreparedImport
    do { prepared = try prepare(url) } catch {
      return BatchItem(name: name, outcome: .failed("\(error)"))
    }
    do {
      let outcome = try adopt(prepared)
      var summary = prepared.summary
      summary.alreadyInLibrary = !outcome.isNew
      return BatchItem(name: name, outcome: outcome.isNew ? .imported(summary, notebook: outcome.record.id) : .alreadyInLibrary(summary, notebook: outcome.record.id))
    } catch {
      try? FileManager.default.removeItem(at: prepared.package)
      return BatchItem(name: name, outcome: .failed("\(error)"))
    }
  }

  public static func name(of url: URL) -> String { url.deletingPathExtension().lastPathComponent }
}

extension Array where Element == BatchItem {
  /// "Imported 3 of 4" for a result title.
  public var title: String {
    let added = filter { if case .imported = $0.outcome { return true } else { return false } }.count
    let already = filter { if case .alreadyInLibrary = $0.outcome { return true } else { return false } }.count
    let failed = filter { if case .failed = $0.outcome { return true } else { return false } }.count
    let cancelled = filter { if case .cancelled = $0.outcome { return true } else { return false } }.count
    if count == 1, let only = first {
      switch only.outcome {
      case .imported: return "Imported “\(only.name)”"
      case .alreadyInLibrary: return "“\(only.name)” is already in your library"
      case .failed: return "Could not import “\(only.name)”"
      case .cancelled: return "Import cancelled"
      }
    }
    var parts = ["\(added) of \(count) imported"]
    if already > 0 { parts.append("\(already) already in library") }
    if failed > 0 { parts.append("\(failed) failed") }
    if cancelled > 0 { parts.append("\(cancelled) cancelled") }
    return parts.joined(separator: ", ")
  }
}
