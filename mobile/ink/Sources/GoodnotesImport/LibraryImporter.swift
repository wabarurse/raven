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
  /// Anything changed that the owner should know.
  public var notes: [String]
  /// Records of the file that were not understood and are not in the notebook, by page ("page 2: 3 records left out (3 x picture)"). Empty when everything was read.
  public var leftOut: [String] = []
  /// How many bytes of them were kept (see `UnknownRecordsSidecar`).
  public var leftOutBytes = 0
  /// How many records were left out (and pages imported with a stand-in).
  public var leftOutRecords = 0
  /// The document was already in the library (imported before, or synced down from a backfill): nothing was added.
  public var alreadyInLibrary = false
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
  /// `ConversionOptions.strict`: the file holds records this build does not understand and the caller wants nothing imported then.
  case unparsed(count: Int, first: String)
  /// The notebook was deleted on this device and the sync has not told the server yet: importing it again now would be undone by that sync.
  case deletedHere(title: String)

  public var description: String {
    switch self {
    case .unparsed(let count, let first): return "This Goodnotes file holds \(count) record(s) ravenink cannot read yet, so nothing was imported (first: \(first))."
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
    // A record that is not understood is left out and told to the owner (the rest of the notebook is imported); only `strict` refuses the file.
    if options.strict, !report.isClean {
      throw LibraryImportFailure.unparsed(count: report.allUnknown.count + report.pageProblems.count, first: report.allUnknown.first?.summary ?? report.pageProblems.first ?? "")
    }
    let converted = try GoodnotesConverter(options: options).convert(document)
    let package = FileManager.default.temporaryDirectory.appendingPathComponent("goodnotes-import-\(UUID().uuidString).inkbook")
    do { try NotebookWriter.write(converted, to: package) } catch {
      try? FileManager.default.removeItem(at: package)
      throw error
    }
    // The bytes of what was left out are kept (in the app's own folder, not in the notebook, never uploaded), so they can be decoded later.
    if !report.allUnknown.isEmpty, let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
      let folder = documents.appendingPathComponent("goodnotes-unknown-records")
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try? UnknownRecordsSidecar(source: source.lastPathComponent, title: document.title, documentID: document.id?.uuidString.lowercased(), report: report)
        .write(to: folder.appendingPathComponent(converted.id.uuidString.lowercased() + ".unknown-records.json"))
    }
    let notes = converted.pageReports.flatMap { r in r.notes.map { "page \(r.pageNumber): \($0)" } }
    let summary = GoodnotesImportSummary(title: document.title, pages: converted.pages.count, strokes: converted.pageReports.reduce(0) { $0 + $1.strokes },
                                         images: converted.pageReports.reduce(0) { $0 + $1.images }, removedPages: report.removedPages.count, notes: notes,
                                         leftOut: report.leftOutSentences, leftOutBytes: report.allUnknown.reduce(0) { $0 + $1.byteCount },
                                         leftOutRecords: report.allUnknown.count + report.pageProblems.count)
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
