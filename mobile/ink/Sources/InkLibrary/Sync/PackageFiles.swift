import Foundation
import InkCore
#if canImport(CryptoKit)
import CryptoKit
#endif

/// SHA-256 in hex: the content hash the server lists for every blob.
enum Digest {
  static func hex(_ data: Data) -> String {
    #if canImport(CryptoKit)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    #else
    fatalError("SHA-256 needs CryptoKit")
    #endif
  }
}

/// One file of a notebook's package that the sync cares about, named as the sync names it (`manifest`, `pages/<uuid>`, `assets/<hash>`).
struct PackageFile {
  enum Kind { case manifest, page(String), asset(String) }
  let name: String
  let kind: Kind
  let url: URL
}

enum PackageFiles {
  /// The manifest, the page files and the asset files of the package at `url`. Missing pieces are just absent (a notebook of one empty page has no page file).
  static func scan(_ url: URL) -> [PackageFile] {
    let fm = FileManager.default
    var out: [PackageFile] = []
    let manifest = url.appendingPathComponent(NotebookPackage.manifestName)
    if fm.fileExists(atPath: manifest.path) { out.append(PackageFile(name: "manifest", kind: .manifest, url: manifest)) }
    let pages = url.appendingPathComponent(NotebookPackage.pagesDirectory)
    for file in ((try? fm.contentsOfDirectory(at: pages, includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "rinkp" {
      let id = file.deletingPathExtension().lastPathComponent.lowercased()
      guard UUID(uuidString: id) != nil else { continue }
      out.append(PackageFile(name: "pages/" + id, kind: .page(id), url: file))
    }
    let assets = url.appendingPathComponent(DirectoryAssetStore.directoryName)
    for file in ((try? fm.contentsOfDirectory(at: assets, includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "img" {
      let hash = file.deletingPathExtension().lastPathComponent.lowercased()
      guard hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) else { continue }
      out.append(PackageFile(name: "assets/" + hash, kind: .asset(hash), url: file))
    }
    return out
  }
}

/// The hash of a file is worked out again only when its size or modification time changed: a sync of a library of big notebooks reads
/// the files that were saved since the last one, not all of them.
final class DigestCache {
  private struct Entry { var size: Int; var modified: Date; var digest: String }
  private var entries: [URL: Entry] = [:]
  private let lock = NSLock()

  /// The file's bytes and hash. Always reads the bytes when they are wanted for an upload (`needBytes`); a hash alone may come from the cache.
  func digest(of file: URL, needBytes: Bool) throws -> (digest: String, data: Data?) {
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    let size = (attributes[.size] as? Int) ?? -1
    let modified = (attributes[.modificationDate] as? Date) ?? .distantPast
    lock.lock()
    let cached = entries[file]
    lock.unlock()
    if let cached, cached.size == size, cached.modified == modified, !needBytes { return (cached.digest, nil) }
    let data = try Data(contentsOf: file)
    let digest = Digest.hex(data)
    lock.lock()
    entries[file] = Entry(size: data.count, modified: modified, digest: digest)
    lock.unlock()
    return (digest, needBytes ? data : nil)
  }
}
