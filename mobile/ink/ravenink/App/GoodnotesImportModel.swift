import SwiftUI
import GoodnotesImport
import InkLibrary

/// The library's "Import Goodnotes file": a `.goodnotes` file (from the file picker, or handed over by Files / the share sheet) is read, converted and written off the main
/// thread (`LibraryImporter.prepare`), then put into the library and opened. Everything is local: the notebook is marked unsynced and the app's own sync uploads
/// it later, like any new notebook. A file the decoder cannot read completely imports nothing and says so.
final class GoodnotesImportModel: ObservableObject {
  enum Status: Equatable, Identifiable {
    case working(String)
    case done(GoodnotesImportSummary, UUID)
    case failed(String)

    var id: String {
      switch self {
      case .working(let name): return "working-\(name)"
      case .done(let s, _): return "done-\(s.title)"
      case .failed(let why): return "failed-\(why)"
      }
    }
  }

  @Published private(set) var status: Status?
  private let library: NotebookLibrary
  private let open: (UUID) -> Void
  private let canImport: Bool

  init(library: NotebookLibrary, canImport: Bool, open: @escaping (UUID) -> Void) {
    self.library = library
    self.canImport = canImport
    self.open = open
  }

  func importFile(_ url: URL) {
    guard canImport, !isWorking else { return }
    let name = url.deletingPathExtension().lastPathComponent
    status = .working(name)
    // A file picked from Files is outside the sandbox until the scope is opened.
    let scoped = url.startAccessingSecurityScopedResource()
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = Result { try LibraryImporter.prepare(url) }
      if scoped { url.stopAccessingSecurityScopedResource() }
      // Files hands a file over as a copy in Documents/Inbox (the app does not open documents in place): the copy is not kept once it is read.
      if Self.isInboxCopy(url) { try? FileManager.default.removeItem(at: url) }
      DispatchQueue.main.async { self?.finish(result) }
    }
  }

  static func isInboxCopy(_ url: URL) -> Bool {
    guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
    return url.resolvingSymlinksInPath().deletingLastPathComponent().path == documents.appendingPathComponent("Inbox").resolvingSymlinksInPath().path
  }

  var isWorking: Bool { if case .working = status { return true } else { return false } }

  private func finish(_ result: Result<PreparedImport, Error>) {
    switch result {
    case .failure(let error):
      status = .failed("\(error)")
    case .success(let prepared):
      do {
        let outcome = try LibraryImporter.adopt(prepared, into: library)
        var summary = prepared.summary
        if !outcome.isNew {
          summary.alreadyInLibrary = true
          summary.notes.insert("This file was imported before: nothing was added. Open shows the notebook already in your library.", at: 0)
        }
        status = .done(summary, outcome.record.id)
      } catch {
        try? FileManager.default.removeItem(at: prepared.package)
        status = .failed("\(error)")
      }
    }
  }

  func openImported() {
    if case .done(_, let id)? = status { open(id) }
    status = nil
  }

  func dismiss() { status = nil }
}

extension GoodnotesImportSummary {
  var message: String {
    var lines = ["\(pages) page\(pages == 1 ? "" : "s"), \(strokes) stroke\(strokes == 1 ? "" : "s")" + (images > 0 ? ", \(images) picture\(images == 1 ? "" : "s")" : "") + "."]
    if removedPages > 0 { lines.append("\(removedPages) page\(removedPages == 1 ? "" : "s") from the Goodnotes trash left out.") }
    if !leftOut.isEmpty {
      lines.append("Not imported (ravenink cannot read these yet):")
      lines += leftOut.prefix(6).map { "• " + $0 }
      if leftOut.count > 6 { lines.append("• and \(leftOut.count - 6) more") }
    }
    lines += notes.prefix(3)
    return lines.joined(separator: "\n")
  }
}
