import Foundation
import InkCore
import InkLibrary
#if canImport(CryptoKit)
import CryptoKit
#endif

/// What happened to one hnote in a run.
public enum ImportOutcome: Equatable {
  case imported(partial: Bool)
  /// Already in the library from an earlier run (nothing was touched).
  case alreadyImported
  /// Imported earlier and ravenh changed it on the server since; ravenink's copy may have been edited, so it is left alone ("import again as a copy" is a tap).
  case changedSinceImport
  /// Imported earlier and removed from ravenink since: not brought back.
  case removedSinceImport
  /// Not on this device, but the server's ink notebooks already have it (imported on another device, or before a reinstall): it arrives with the next sync.
  /// Importing it again here would push a second version of the same notebook and end as a conflict copy.
  case onServer
  case failed(String)
}

public struct ImportItem: Equatable {
  public var hnoteID: String
  public var title: String
  public var outcome: ImportOutcome
  public var counts: ImportCounts
  public var warnings: [ImportWarning]
}

public struct ImportSummary: Equatable {
  public var items: [ImportItem] = []
  /// The run stopped before the end (a rejected token, no connection, cancelled): the rest is for the next run.
  public var stopped: String?
  public var total = 0

  public var imported: [ImportItem] { items.filter { if case .imported = $0.outcome { return true } else { return false } } }
  public var failed: [ImportItem] { items.filter { if case .failed = $0.outcome { return true } else { return false } } }
  public var skipped: [ImportItem] { items.filter { [.alreadyImported, .changedSinceImport, .removedSinceImport, .onServer].contains($0.outcome) } }
  public var counts: ImportCounts {
    var c = ImportCounts()
    for item in imported { c.pages += item.counts.pages; c.strokes += item.counts.strokes; c.images += item.counts.images; c.markerStrokes += item.counts.markerStrokes }
    return c
  }
}

/// Progress of a run (observer pattern: the app's model watches, nothing polls).
public protocol HnoteImportObserver: AnyObject {
  func importDidPlan(notebooks: Int)
  func importDidStart(notebook index: Int, of total: Int, title: String, pages: Int)
  func importDidFinish(page: Int, of total: Int)
  func importDidFinish(notebook item: ImportItem)
  func importDidFinish(summary: ImportSummary)
}

public extension HnoteImportObserver {
  func importDidPlan(notebooks: Int) {}
  func importDidStart(notebook index: Int, of total: Int, title: String, pages: Int) {}
  func importDidFinish(page: Int, of total: Int) {}
  func importDidFinish(notebook item: ImportItem) {}
  func importDidFinish(summary: ImportSummary) {}
}

/// What the server's ink notebooks already hold (read only): the notebooks there and the ones deleted there. A device that has not pulled them yet must not
/// import them again (same ids: the push would lose to the server's version and leave a "(conflict copy)" of every notebook, or bring back one deleted elsewhere).
public protocol InkNotebookLookup {
  func serverNotebooks() async throws -> (live: Set<UUID>, deleted: Set<UUID>)
}

/// The lookup through the sync's own client: one pull from the start (metadata only; GET).
public struct InkApiNotebookLookup: InkNotebookLookup {
  private let api: InkApi
  public init(api: InkApi) { self.api = api }

  public func serverNotebooks() async throws -> (live: Set<UUID>, deleted: Set<UUID>) {
    let all = try await api.pull(since: 0)
    let live = Set(all.notebooks.filter { !$0.deleted }.compactMap { UUID(uuidString: $0.id) })
    let deleted = Set(all.deleted.compactMap { UUID(uuidString: $0.id) }).union(all.notebooks.filter { $0.deleted }.compactMap { UUID(uuidString: $0.id) })
    return (live, deleted)
  }
}

/// The use case: read every hnote of the server (read only), turn each into a ravenink notebook in a staging directory, check it, and adopt it into the library.
/// Idempotent (the notebook's id IS the hnote's id), resumable (one notebook at a time, the ledger written after each), never writes to the server.
public final class HnoteImporter {
  public let observers = ObserverList<HnoteImportObserver>()
  private let source: HnoteSource
  private let lookup: InkNotebookLookup?
  private var onServer: (live: Set<UUID>, deleted: Set<UUID>) = ([], [])
  private let library: NotebookLibrary
  private let ledger: ImportLedger
  private let converter: HnoteConverter
  private let staging: URL
  private let deviceShortSide: Double?
  private let now: () -> Date
  private let retries: Int
  private let backoff: (Int) async -> Void
  private let lock = NSLock()
  private var cancelled = false
  private var running = false

  public init(
    source: HnoteSource, lookup: InkNotebookLookup? = nil, library: NotebookLibrary, decoder: DrawingDecoder, deviceShortSide: Double? = nil, now: @escaping () -> Date = Date.init,
    retries: Int = 3, backoff: @escaping (Int) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0) * 700_000_000) }
  ) throws {
    self.source = source
    self.lookup = lookup
    self.library = library
    self.ledger = try ImportLedger(directory: library.root)
    self.converter = HnoteConverter(decoder: decoder)
    self.staging = library.root.appendingPathComponent("import-staging", isDirectory: true)
    self.deviceShortSide = deviceShortSide
    self.now = now
    self.retries = max(retries, 1)
    self.backoff = backoff
  }

  public var ledgerEntries: [LedgerEntry] { ledger.entries }

  /// Finishes the notebook in hand and stops.
  public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
  private func beginRun() -> Bool {
    lock.lock(); defer { lock.unlock() }
    if running { return false }
    running = true
    cancelled = false
    return true
  }

  private func endRun() { lock.lock(); running = false; lock.unlock() }

  private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

  /// The notebook an hnote becomes: its own id (lower case) when it is a UUID, else a stable id from its text.
  public static func notebookID(for hnoteID: String) -> UUID {
    if let uuid = UUID(uuidString: hnoteID) { return uuid }
    #if canImport(CryptoKit)
    var bytes = Array(SHA256.hash(data: Data(hnoteID.utf8)).prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x50
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    #else
    return UUID()
    #endif
  }

  // MARK: A run

  /// Lists what the server has (no changes anywhere): the count the app shows before the run.
  public func scan() async throws -> [HnoteDTO] { try await source.snapshot() }

  @discardableResult
  public func run() async -> ImportSummary {
    var summary = ImportSummary()
    guard beginRun() else { summary.stopped = "an import is already running"; return summary }
    defer { endRun() }
    do {
      let hnotes = try await source.snapshot()
      onServer = try await serverNotebooks()
      summary.total = hnotes.count
      observers.notify { $0.importDidPlan(notebooks: hnotes.count) }
      for (i, hnote) in hnotes.enumerated() {
        if isCancelled { summary.stopped = "cancelled"; break }
        let item = await importOne(hnote, index: i, of: hnotes.count, asCopy: false)
        summary.items.append(item)
        observers.notify { $0.importDidFinish(notebook: item) }
        if case .failed(let why) = item.outcome, Self.stopsTheRun(why) { summary.stopped = why; break }
      }
    } catch {
      summary.stopped = Self.describe(error)
    }
    observers.notify { $0.importDidFinish(summary: summary) }
    return summary
  }

  /// "Import again as a copy": a new notebook of its own from the hnote's current state.
  public func importAgainAsCopy(hnoteID: String) async -> ImportItem? {
    guard let hnote = try? await source.snapshot().first(where: { $0.id == hnoteID }) else { return nil }
    return await importOne(hnote, index: 0, of: 1, asCopy: true)
  }

  // MARK: One notebook

  private func importOne(_ hnote: HnoteDTO, index: Int, of total: Int, asCopy: Bool) async -> ImportItem {
    let title = Self.title(of: hnote)
    func item(_ outcome: ImportOutcome, counts: ImportCounts = ImportCounts(), warnings: [ImportWarning] = []) -> ImportItem {
      ImportItem(hnoteID: hnote.id, title: title, outcome: outcome, counts: counts, warnings: warnings)
    }
    let id = asCopy ? UUID() : Self.notebookID(for: hnote.id)
    let ledgerKey = asCopy ? "\(hnote.id)#copy-\(id.uuidString.prefix(8))" : hnote.id
    if !asCopy {
      let entry = ledger.entry(for: hnote.id)
      if library.record(id) != nil {
        if let entry, hnote.updatedAt.timeIntervalSince(entry.hnoteUpdatedAt) > 1 { return item(.changedSinceImport) }
        if entry == nil { try? ledger.record(Self.recovered(hnote, id: id, title: title, at: now())) }
        return item(.alreadyImported)
      }
      if let entry, entry.status != .failed { return item(.removedSinceImport) }
      if onServer.live.contains(id) { return item(.onServer) }
      if onServer.deleted.contains(id) { return item(.removedSinceImport) }
    }
    observers.notify { $0.importDidStart(notebook: index, of: total, title: title, pages: hnote.pages.count) }
    do {
      let bundle = try await fetch(hnote)
      let directory = staging.appendingPathComponent(id.uuidString, isDirectory: true)
      try? FileManager.default.removeItem(at: directory)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let converted = try converter.convert(bundle, assets: NotebookAssembler.assetStore(at: directory))
      try NotebookAssembler().write(converted, to: directory)
      let check = try NotebookAssembler().verify(directory)
      guard check.pages == converted.counts.pages, check.strokes == converted.counts.strokes, check.images == converted.counts.images else {
        try? FileManager.default.removeItem(at: directory)
        throw DrawingDecodeError("the notebook read back differently (\(check.pages) pages, \(check.strokes) strokes, \(check.images) pictures)")
      }
      let record = try library.adoptImported(
        directory: directory, id: id, title: asCopy ? title + " (imported again)" : title, createdAt: hnote.createdAt, editedAt: hnote.updatedAt, bookmarked: hnote.isPinned, landsOnContent: hnote.isInfinite)
      let partial = !converted.warnings.isEmpty
      let entry = LedgerEntry(
        hnoteID: ledgerKey, notebookID: record.id, title: title, hnoteUpdatedAt: hnote.updatedAt, importedAt: now(), status: partial ? .partial : .imported,
        counts: converted.counts, naturalWidth: converted.naturalWidth, widthSource: converted.widthSource, warnings: converted.warnings, failure: nil)
      try? ledger.record(entry)
      return item(.imported(partial: partial), counts: converted.counts, warnings: converted.warnings)
    } catch {
      let why = Self.describe(error)
      try? ledger.record(LedgerEntry(
        hnoteID: ledgerKey, notebookID: id, title: title, hnoteUpdatedAt: hnote.updatedAt, importedAt: now(), status: .failed, counts: ImportCounts(),
        naturalWidth: 0, widthSource: .fallback, warnings: [], failure: why))
      try? FileManager.default.removeItem(at: staging.appendingPathComponent(id.uuidString))
      return item(.failed(why))
    }
  }

  /// The server's ink notebooks; none when it has no ink notebooks route yet (an older backend: nothing can be there).
  private func serverNotebooks() async throws -> (live: Set<UUID>, deleted: Set<UUID>) {
    guard let lookup else { return ([], []) }
    do { return try await lookup.serverNotebooks() } catch ApiFailure.serverLacksInkNotebooks { return ([], []) }
  }

  private func fetch(_ hnote: HnoteDTO) async throws -> HnoteBundle {
    var blobs: [String: HnotePageBlobs] = [:]
    var previewPixels: (width: Int, height: Int)?
    let pages = hnote.orderedPages
    for (i, page) in pages.enumerated() {
      var out = HnotePageBlobs()
      if page.drawingUrl != nil {
        if let data = try await get(.drawing(hnote: hnote.id, page: page.id)) { out.drawing = data } else { out.missing.append("drawing") }
      }
      if page.backgroundUrl != nil {
        if let data = try await get(.background(hnote: hnote.id, page: page.id)) { out.background = data } else { out.missing.append("background") }
      }
      for image in page.images {
        if let data = try await get(.image(hnote: hnote.id, page: page.id, image: image.id)) { out.images[image.id] = data } else { out.missing.append("picture") }
      }
      if i == 0, page.previewUrl != nil, !hnote.isInfinite, let data = try? await get(.preview(hnote: hnote.id, page: page.id)) {
        previewPixels = ImageHeader.pixelSize(of: data)
      }
      blobs[page.id] = out
      let done = i + 1
      observers.notify { $0.importDidFinish(page: done, of: pages.count) }
    }
    return HnoteBundle(hnote: hnote, blobs: blobs, previewPixels: previewPixels, deviceShortSide: deviceShortSide)
  }

  /// A fetch with retries for a connection that drops; a 401 is not retried.
  private func get(_ blob: HnoteBlob) async throws -> Data? {
    var attempt = 0
    while true {
      do { return try await source.data(of: blob) } catch ApiFailure.unauthorized {
        throw ApiFailure.unauthorized
      } catch {
        attempt += 1
        if attempt >= retries { throw error }
        await backoff(attempt)
      }
    }
  }

  // MARK: Helpers

  static func title(of hnote: HnoteDTO) -> String {
    let t = (hnote.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? "Untitled" : t
  }

  static func recovered(_ hnote: HnoteDTO, id: UUID, title: String, at date: Date) -> LedgerEntry {
    LedgerEntry(
      hnoteID: hnote.id, notebookID: id, title: title, hnoteUpdatedAt: hnote.updatedAt, importedAt: date, status: .imported, counts: ImportCounts(), naturalWidth: 0,
      widthSource: .fallback, warnings: [], failure: nil)
  }

  public static func describe(_ error: Error) -> String {
    if let failure = error as? ApiFailure { return failure.description }
    return "\(error)"
  }

  /// A failure that every other notebook would meet too.
  static func stopsTheRun(_ why: String) -> Bool {
    why == ApiFailure.unauthorized.description || why.hasPrefix(SyncText.unreachable) || why == ApiFailure.notConfigured.description
  }
}
