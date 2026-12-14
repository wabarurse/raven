import SwiftUI
import UIKit
import InkCore
import InkImport
import InkLibrary

/// The import of ravenh's notebooks, as the settings screen sees it: the phase, the progress, the summary. An observer of the importer (which runs off the main thread);
/// the screen calls `start`, `cancel`, `importAgain` and reads what is published: it never touches a file or the server.
@MainActor
final class ImportModel: ObservableObject, HnoteImportObserver {
  enum Phase: Equatable {
    case idle
    case scanning
    case ready(found: Int)
    case running
    case finished
    case failed(String)
  }

  @Published private(set) var phase = Phase.idle
  @Published private(set) var progress = 0.0
  @Published private(set) var status = ""
  @Published private(set) var summary: ImportSummary?
  /// What an earlier run did, by hnote (from the ledger): "imported 14 Dec · 1 240 strokes".
  @Published private(set) var earlier: [LedgerEntry] = []

  private let library: NotebookLibrary
  private let makeSource: () -> HnoteSource
  /// The server's ink notebooks, so a device that has not pulled them yet does not import them a second time (nil: none to ask, the generated test notebooks).
  private let makeLookup: () -> InkNotebookLookup?
  private var importer: HnoteImporter?
  private var total = 1
  private var current = 0

  nonisolated init(library: NotebookLibrary, makeSource: @escaping () -> HnoteSource, makeLookup: @escaping () -> InkNotebookLookup? = { nil }) {
    self.library = library
    self.makeSource = makeSource
    self.makeLookup = makeLookup
  }

  /// Reads the ledger of earlier runs (the settings screen asks when it appears).
  func refresh() { reloadLedger() }

  var isRunning: Bool { phase == .running || phase == .scanning }

  /// Asks the server how many notebooks it has (a read), so the person sees the number before starting.
  func scan() {
    guard !isRunning else { return }
    phase = .scanning
    status = "Reading the server…"
    let source = makeSource()
    Task {
      do {
        let found = try await source.snapshot()
        phase = .ready(found: found.count)
        status = found.isEmpty ? "The server has no ravenh notebooks." : "\(found.count) notebook\(found.count == 1 ? "" : "s") on the server."
      } catch {
        phase = .failed(HnoteImporter.describe(error))
        status = HnoteImporter.describe(error)
      }
    }
  }

  func start() {
    guard !isRunning else { return }
    do {
      let importer = try HnoteImporter(source: makeSource(), lookup: makeLookup(), library: library, decoder: PencilKitDrawingDecoder(), deviceShortSide: Self.deviceShortSide)
      importer.observers.add(self)
      self.importer = importer
      phase = .running
      progress = 0
      summary = nil
      status = "Reading the server…"
      Task.detached { [weak self] in
        let result = await importer.run()
        await MainActor.run { self?.finish(result) }
      }
    } catch {
      phase = .failed("\(error)")
      status = "\(error)"
    }
  }

  func cancel() { importer?.cancel(); status = "Stopping after this notebook…" }

  func importAgain(_ hnoteID: String) {
    guard !isRunning, let importer = try? self.importer ?? HnoteImporter(source: makeSource(), lookup: makeLookup(), library: library, decoder: PencilKitDrawingDecoder(), deviceShortSide: Self.deviceShortSide) else { return }
    self.importer = importer
    phase = .running
    Task.detached { [weak self] in
      _ = await importer.importAgainAsCopy(hnoteID: hnoteID)
      await MainActor.run { self?.phase = .finished; self?.reloadLedger() }
    }
  }

  private func finish(_ result: ImportSummary) {
    summary = result
    phase = result.stopped != nil && result.items.isEmpty ? .failed(result.stopped ?? "") : .finished
    progress = 1
    status = Self.describe(result)
    reloadLedger()
  }

  private func reloadLedger() {
    earlier = ((try? ImportLedger(directory: library.root))?.entries ?? []).filter { $0.status != .failed }.sorted { $0.title < $1.title }
  }

  /// The summary as the person reads it.
  static func describe(_ s: ImportSummary) -> String {
    var parts = ["\(s.imported.count) imported"]
    if !s.skipped.isEmpty { parts.append("\(s.skipped.count) already there or changed since") }
    if !s.failed.isEmpty { parts.append("\(s.failed.count) failed") }
    let c = s.counts
    parts.append("\(c.pages) pages, \(c.strokes) strokes")
    if let stopped = s.stopped { parts.append("stopped: \(stopped)") }
    return parts.joined(separator: " · ")
  }

  /// The report, as text to copy.
  var report: String {
    guard let s = summary else { return "" }
    var lines = [Self.describe(s)]
    for item in s.items {
      lines.append("\(item.title): \(item.outcome)\(item.counts.strokes > 0 ? " (\(item.counts.pages) pages, \(item.counts.strokes) strokes)" : "")")
      for w in item.warnings { lines.append("  - \(w.page.map { "page \($0): " } ?? "")\(w.message)") }
    }
    return lines.joined(separator: "\n")
  }

  /// The importing device's shorter screen side, only on an iPad (ravenh was an iPad app: its pages were that wide).
  static var deviceShortSide: Double? {
    guard UIDevice.current.userInterfaceIdiom == .pad else { return nil }
    let b = UIScreen.main.bounds
    return Double(min(b.width, b.height))
  }

  // MARK: HnoteImportObserver (called off the main thread)

  nonisolated func importDidPlan(notebooks: Int) {
    Task { @MainActor in self.total = max(notebooks, 1); self.current = 0 }
  }

  nonisolated func importDidStart(notebook index: Int, of total: Int, title: String, pages: Int) {
    Task { @MainActor in
      self.current = index
      self.status = "Notebook \(index + 1) of \(total) · \(title)"
      self.progress = Double(index) / Double(max(total, 1))
    }
  }

  nonisolated func importDidFinish(page: Int, of pages: Int) {
    Task { @MainActor in
      self.progress = (Double(self.current) + Double(page) / Double(max(pages, 1))) / Double(max(self.total, 1))
      self.status = "Notebook \(self.current + 1) of \(self.total) · page \(page) of \(pages)"
    }
  }
}
