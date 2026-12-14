import Foundation

/// What the importer did with one hnote: the hnote id → the notebook id it became, and enough to explain it later.
public struct LedgerEntry: Codable, Equatable {
  public enum Status: String, Codable, Equatable {
    /// Every page was read.
    case imported
    /// The notebook is in the library but a page (or picture) could not be read; see the warnings.
    case partial
    case failed
  }

  public var hnoteID: String
  public var notebookID: UUID
  public var title: String
  /// The hnote's own `updatedAt` when it was imported: a newer one on the server means ravenh changed it since.
  public var hnoteUpdatedAt: Date
  public var importedAt: Date
  public var status: Status
  public var counts: ImportCounts
  public var naturalWidth: Double
  public var widthSource: NaturalWidthSource
  public var warnings: [ImportWarning]
  public var failure: String?
}

public struct ImportLedgerFile: Codable, Equatable {
  public var version = 1
  public var entries: [LedgerEntry] = []
}

/// `<library>/hnote-import.json`: written atomically after each notebook, so an interrupted run loses at most the notebook in hand. A file that cannot be read is
/// an error (never silently replaced by an empty one: the notebook ids are deterministic, so a lost ledger would still not duplicate, but the owner is told).
public final class ImportLedger {
  public static let fileName = "hnote-import.json"
  private let url: URL
  private var file: ImportLedgerFile
  private let lock = NSLock()

  public init(directory: URL) throws {
    url = directory.appendingPathComponent(Self.fileName)
    if FileManager.default.fileExists(atPath: url.path) {
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      do { file = try decoder.decode(ImportLedgerFile.self, from: try Data(contentsOf: url)) } catch {
        throw DrawingDecodeError("the import ledger could not be read: \(error.localizedDescription)")
      }
    } else {
      file = ImportLedgerFile()
    }
  }

  public var entries: [LedgerEntry] { lock.lock(); defer { lock.unlock() }; return file.entries }

  public func entry(for hnoteID: String) -> LedgerEntry? {
    lock.lock(); defer { lock.unlock() }
    return file.entries.first { $0.hnoteID == hnoteID }
  }

  public func record(_ entry: LedgerEntry) throws {
    lock.lock(); defer { lock.unlock() }
    file.entries.removeAll { $0.hnoteID == entry.hnoteID }
    file.entries.append(entry)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(file).write(to: url, options: .atomic)
  }
}
