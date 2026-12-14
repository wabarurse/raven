import CryptoKit
import Foundation
import InkCore

/// Ids derived from the Goodnotes file's own ids (name-based UUIDs, version 5), so importing one document twice, by the command-line tool, by the app, or by
/// both, makes the same notebook, the same pages and the same picture ids: the same bytes, the same sync fingerprint, no duplicate. Nothing random is
/// used anywhere in the conversion.
public enum DeterministicID {
  /// The namespace of every id this importer makes (a fixed random UUID; never change it: every id derived so far would change).
  public static let namespace = UUID(uuidString: "6F0C3E5A-1B7D-5C84-9A2E-D1B4F7A3C960")!

  /// RFC 4122 version 5: SHA-1 of the namespace's bytes then the name, with the version and variant bits set.
  public static func uuid5(namespace: UUID, name: String) -> UUID {
    var input = Data(withUnsafeBytes(of: namespace.uuid) { Data($0) })
    input.append(Data(name.utf8))
    var bytes = Array(Insecure.SHA1.hash(data: input).prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x50
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
  }

  /// The notebook's id: from the Goodnotes document id, which every copy of the document carries.
  public static func notebook(documentID: UUID) -> UUID { uuid5(namespace: namespace, name: "notebook:" + documentID.uuidString.uppercased()) }

  /// A notebook of a file with no document id: from its pages' ids.
  public static func notebook(pageIDs: [UUID]) -> UUID { uuid5(namespace: namespace, name: "pages:" + pageIDs.map { $0.uuidString.uppercased() }.sorted().joined(separator: ",")) }

  /// A ravenink page's id: from the Goodnotes page's id.
  public static func page(goodnotesID: UUID) -> PageID { PageID(uuid5(namespace: namespace, name: "page:" + goodnotesID.uuidString.uppercased())) }

  /// The id of the `index`th picture of a page.
  public static func image(page: PageID, index: Int) -> ImageID {
    let id = uuid5(namespace: namespace, name: "image:\(page.raw.uuidString.uppercased()):\(index)")
    let raw = withUnsafeBytes(of: id.uuid) { $0.load(as: UInt64.self) }
    return ImageID(raw == 0 ? 1 : raw)
  }
}
