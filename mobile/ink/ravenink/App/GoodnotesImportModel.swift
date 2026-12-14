import SwiftUI
import GoodnotesImport
import InkLibrary

/// The library's "Import Goodnotes files": one or many `.goodnotes` files (from the file picker, or handed over by Files / AirDrop / the share sheet, which calls once per
/// file) go through a `BatchImporter`: one after another off the main thread, one file in memory at a time, each put into the library on the main thread. A failure or
/// records that are not understood in one file never stop the others; Cancel stops after the file in hand and keeps what is finished. Everything is local: new
/// notebooks are marked unsynced and the app's own sync uploads them later. One result for the whole batch, listing every file.
final class GoodnotesImportModel: ObservableObject {
  enum Status: Equatable {
    case working(BatchProgress)
    case done([BatchItem])
  }

  @Published private(set) var status: Status?
  private let library: NotebookLibrary
  private let openNotebook: (UUID) -> Void
  private let canImport: Bool
  /// What this batch has finished, kept until the result is dismissed (files handed over a moment after the first join the same result).
  private var finished: [BatchItem] = []
  /// A UI test's pause per file (`-RAVENINK_IMPORT_DELAY`), so the progress can be seen and cancelled; zero in the app.
  private let pause: TimeInterval
  private lazy var batch = BatchImporter(
    prepare: { [pause] url in
      // A file picked from Files is outside the sandbox until the scope is opened.
      let scoped = url.startAccessingSecurityScopedResource()
      defer {
        if scoped { url.stopAccessingSecurityScopedResource() }
        // Files hands a file over as a copy in Documents/Inbox (the app does not open documents in place): the copy is not kept once it is read.
        if Self.isInboxCopy(url) { try? FileManager.default.removeItem(at: url) }
      }
      if pause > 0 { Thread.sleep(forTimeInterval: pause) }
      return try LibraryImporter.prepare(url)
    },
    adopt: { [unowned self] prepared in
      // The library tells its observers (the screens) when it changes: that is the main thread's.
      try DispatchQueue.main.sync { try LibraryImporter.adopt(prepared, into: self.library) }
    },
    discard: { url in
      // A file cancelled before it was read: its Files Inbox copy is not kept either.
      if Self.isInboxCopy(url) { try? FileManager.default.removeItem(at: url) }
    })

  init(library: NotebookLibrary, canImport: Bool, pause: TimeInterval = 0, open: @escaping (UUID) -> Void) {
    self.library = library
    self.canImport = canImport
    self.pause = pause
    self.openNotebook = open
  }

  func importFile(_ url: URL) { importFiles([url]) }

  /// Adds files to the batch (starts it when none is running). Call on the main thread.
  func importFiles(_ urls: [URL]) {
    guard canImport, !urls.isEmpty else { return }
    if !isWorking { status = .working(BatchProgress(current: 0, total: urls.count, name: BatchImporter.name(of: urls[0]), cancelling: false)) }
    guard batch.enqueue(urls) else { return }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self else { return }
      let items = self.batch.run { step in
        DispatchQueue.main.async { if self.isWorking { var p = step; p.cancelling = self.batch.isCancelling; self.status = .working(p) } }
      }
      DispatchQueue.main.async { self.finishRun(items) }
    }
  }

  static func isInboxCopy(_ url: URL) -> Bool {
    guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
    return url.resolvingSymlinksInPath().deletingLastPathComponent().path == documents.appendingPathComponent("Inbox").resolvingSymlinksInPath().path
  }

  var isWorking: Bool { if case .working = status { return true } else { return false } }

  /// Stops after the file in hand (the ones finished stay imported).
  func cancel() {
    batch.cancel()
    if case .working(var p)? = status {
      p.cancelling = true
      status = .working(p)
    }
  }

  private func finishRun(_ items: [BatchItem]) {
    finished += items
    status = .done(finished)
  }

  /// Opens a notebook of the result and closes it.
  func open(_ notebook: UUID) {
    openNotebook(notebook)
    dismiss()
  }

  func dismiss() {
    finished = []
    status = nil
  }
}
