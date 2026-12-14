import Foundation
import GoodnotesDecoder
import InkLibrary

/// What an import found, for a message to the owner.
public struct GoodnotesImportSummary: Equatable {
  public var title: String
  public var pages: Int
  public var strokes: Int
  public var images: Int
  /// Pages the document keeps in its trash (left out).
  public var removedPages: Int
  /// Anything changed or left out that the owner should know.
  public var notes: [String]
}

/// A notebook converted and written to a temporary package, not yet in a library.
public struct PreparedImport {
  public let package: URL
  public let summary: GoodnotesImportSummary
  /// The notebook's id, derived from the Goodnotes document (`DeterministicID`).
  public let notebookID: UUID
}

/// Where an adoption ended up: the notebook in the library, and whether this import made it or it was already there.
public struct AdoptOutcome {
  public let record: NotebookRecord
  public let isNew: Bool
}

public enum LibraryImportFailure: Error, Equatable, CustomStringConvertible {
  /// The file holds records this build does not understand; nothing is imported rather than a notebook with content missing.
  case unparsed(count: Int, first: String)
  /// The notebook was deleted on this device and the sync has not told the server yet: importing it again now would be undone by that sync.
  case deletedHere(title: String)

  public var description: String {
    switch self {
    case .unparsed(let count, let first): return "This Goodnotes file holds \(count) item(s) ravenink cannot read yet, so nothing was imported (first: \(first))."
    case .deletedHere(let title): return "“\(title)” was imported before and deleted on this device. It can be imported again after the next sync."
    }
  }
}

/// The in-app import: the same decoder, converter and writer as the command-line tool, split in two so the slow half (reading, converting, writing) runs off the
/// main thread and only the adoption into the library (a directory move and an index write) runs where the library is used.
public enum LibraryImporter {
  /// Decodes and converts the `.goodnotes` file at `source` and writes the package to a temporary directory. Touches no library and no network.
  public static func prepare(_ source: URL, options: ConversionOptions = ConversionOptions()) throws -> PreparedImport {
    let (document, report) = try GoodnotesReader(keepRemovedPages: options.includeRemovedPages).read(contentsOf: source)
    if !report.isClean {
      let all = report.unparsed + report.pages.flatMap { $0.unparsed }
      throw LibraryImportFailure.unparsed(count: all.count, first: all.first ?? "")
    }
    let converted = try GoodnotesConverter(options: options).convert(document)
    let package = FileManager.default.temporaryDirectory.appendingPathComponent("goodnotes-import-\(UUID().uuidString).inkbook")
    do { try NotebookWriter.write(converted, to: package) } catch {
      try? FileManager.default.removeItem(at: package)
      throw error
    }
    let notes = converted.pageReports.flatMap { r in r.notes.map { "page \(r.pageNumber): \($0)" } }
    let summary = GoodnotesImportSummary(title: document.title, pages: converted.pages.count, strokes: converted.pageReports.reduce(0) { $0 + $1.strokes },
                                         images: converted.pageReports.reduce(0) { $0 + $1.images }, removedPages: report.removedPages.count, notes: notes)
    return PreparedImport(package: package, summary: summary, notebookID: converted.id)
  }

  /// Puts a prepared package into the library (it moves the package) under the notebook's derived id and returns the notebook's record. A notebook of that id already in the
  /// library (this document imported before, by the app or by the backfill and synced down) is not imported again: the package is dropped and the existing record returned
  /// with `isNew` false. The library marks a new notebook unsynced; the app's own sync uploads it when it next runs.
  @discardableResult
  public static func adopt(_ prepared: PreparedImport, into library: NotebookLibrary) throws -> AdoptOutcome {
    do {
      return AdoptOutcome(record: try library.adopt(directory: prepared.package, title: prepared.summary.title, id: prepared.notebookID), isNew: true)
    } catch NotebookLibrary.Failure.exists(let id) {
      try? FileManager.default.removeItem(at: prepared.package)
      guard let existing = library.records.first(where: { $0.id == id }) else { throw LibraryImportFailure.deletedHere(title: prepared.summary.title) }
      return AdoptOutcome(record: existing, isNew: false)
    }
  }
}
