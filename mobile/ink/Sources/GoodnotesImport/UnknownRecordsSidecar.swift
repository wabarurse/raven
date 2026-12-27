import Foundation
import GoodnotesDecoder

/// The records the decoder left out, written beside the converted output as `<name>.unknown-records.json` (never inside the package, so never uploaded): their
/// raw bytes in base64 and a readable tree of each, so they can be decoded later without the original file.
public struct UnknownRecordsSidecar: Codable, Equatable {
  public struct Entry: Codable, Equatable {
    public var page: Int?
    public var noteId: String?
    public var recordIndex: Int?
    public var id: String?
    public var label: String
    public var reason: String
    public var bytes: Int
    public var tree: [[String]]
    public var recordsBase64: [String]
  }

  public var version = 1
  public var source: String
  public var title: String
  public var goodnotesDocumentId: String?
  public var entries: [Entry]

  public init(source: String, title: String, documentID: String?, report: DecodeReport) {
    self.source = source
    self.title = title
    goodnotesDocumentId = documentID
    entries = report.allUnknown.map { record in
      var page: Int?, note: String?, index: Int?
      if case .page(let n, let id, let i) = record.place { (page, note, index) = (n, id, i) }
      return Entry(page: page, noteId: note, recordIndex: index, id: record.id, label: record.label, reason: record.reason, bytes: record.byteCount,
                   tree: record.records.map { ProtoDump.text($0) }, recordsBase64: record.records.map { Data($0).base64EncodedString() })
    }
  }

  public static func fileName(forPackage package: String) -> String { (package as NSString).deletingPathExtension + ".unknown-records.json" }

  public func write(to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(self).write(to: url, options: .atomic)
  }
}
