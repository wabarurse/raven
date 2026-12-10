import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Where the bytes of a notebook's images are kept: one file per distinct picture, named by the SHA-256 of its bytes, so the same photo
/// put on ten pages (or copied, duplicated, pasted) is stored once, and a page file refers to it by that name. Reads are lazy (the page
/// file holds only sizes) and may come from any thread.
public protocol AssetStore: AnyObject {
  /// Stores `data` (a JPEG, PNG or HEIC file as it is) and returns its identity; storing the same bytes again changes nothing.
  func put(_ data: Data) throws -> AssetID
  func data(for id: AssetID) throws -> Data
  func contains(_ id: AssetID) -> Bool
  /// How many files and how many bytes the store holds (the HUD).
  var statistics: AssetStatistics { get }
}

public struct AssetStatistics: Equatable {
  public var files = 0
  public var bytes = 0

  public init(files: Int = 0, bytes: Int = 0) {
    self.files = files
    self.bytes = bytes
  }
}

public enum AssetFailure: Error, Equatable, CustomStringConvertible {
  case missing(String)
  case damaged(String)

  public var description: String {
    switch self {
    case .missing(let id): return "the image file \(id) is missing"
    case .damaged(let id): return "the image file \(id) does not match its name"
    }
  }
}

/// SHA-256, the identity of a picture.
public enum AssetHash {
  public static func id(of data: Data) -> AssetID {
    #if canImport(CryptoKit)
    return AssetID(bytes: Array(SHA256.hash(data: data)))!
    #else
    fatalError("SHA-256 needs CryptoKit")
    #endif
  }
}

/// Assets in memory (a run that keeps nothing on disk, and the tests).
public final class MemoryAssetStore: AssetStore {
  private var files: [AssetID: Data] = [:]
  private let lock = NSLock()

  public init() {}

  public func put(_ data: Data) throws -> AssetID {
    let id = AssetHash.id(of: data)
    lock.lock(); defer { lock.unlock() }
    files[id] = data
    return id
  }

  public func data(for id: AssetID) throws -> Data {
    lock.lock(); defer { lock.unlock() }
    guard let data = files[id] else { throw AssetFailure.missing(id.hex) }
    return data
  }

  public func contains(_ id: AssetID) -> Bool {
    lock.lock(); defer { lock.unlock() }
    return files[id] != nil
  }

  public var statistics: AssetStatistics {
    lock.lock(); defer { lock.unlock() }
    return AssetStatistics(files: files.count, bytes: files.values.reduce(0) { $0 + $1.count })
  }
}

/// Assets in the notebook's directory: `name.inkbook/assets/<sha-256 hex>.img`, written atomically (a temporary file renamed into place),
/// so a crash leaves either no file or the whole file. A file is verified against its name when it is read.
public final class DirectoryAssetStore: AssetStore {
  public static let directoryName = "assets"
  public let url: URL
  private let lock = NSLock()
  private var known: Set<AssetID> = []
  private var knownBytes = 0
  /// Files already checked against their names this run: a file is hashed once per session, not once per decode (a PDF of 50 MB is read for every
  /// page raster, a picture for every texture tier).
  private var verified: Set<AssetID> = []

  public init(notebook: URL) {
    url = notebook.appendingPathComponent(Self.directoryName)
    for name in (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] where name.hasSuffix(".img") {
      guard let id = AssetID(hex: String(name.dropLast(4))) else { continue }
      known.insert(id)
      knownBytes += ((try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(name).path)[.size]) as? Int) ?? 0
    }
  }

  public static func fileName(for id: AssetID) -> String { id.hex + ".img" }
  public func fileURL(for id: AssetID) -> URL { url.appendingPathComponent(Self.fileName(for: id)) }

  public func put(_ data: Data) throws -> AssetID {
    let id = AssetHash.id(of: data)
    lock.lock(); defer { lock.unlock() }
    if known.contains(id) { return id }
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try data.write(to: fileURL(for: id), options: .atomic)
    known.insert(id)
    verified.insert(id)
    knownBytes += data.count
    return id
  }

  /// The file's bytes, mapped when the system allows (a large PDF is not copied into memory). Its SHA-256 is checked against its name the
  /// first time it is read in this run, never again (it is written atomically and named by its hash: it does not change under us).
  public func data(for id: AssetID) throws -> Data {
    guard let data = try? Data(contentsOf: fileURL(for: id), options: .mappedIfSafe) else { throw AssetFailure.missing(id.hex) }
    lock.lock()
    let checked = verified.contains(id)
    lock.unlock()
    if checked { return data }
    guard AssetHash.id(of: data) == id else { throw AssetFailure.damaged(id.hex) }
    lock.lock()
    verified.insert(id)
    lock.unlock()
    return data
  }

  public func contains(_ id: AssetID) -> Bool {
    lock.lock(); defer { lock.unlock() }
    return known.contains(id)
  }

  public var statistics: AssetStatistics {
    lock.lock(); defer { lock.unlock() }
    return AssetStatistics(files: known.count, bytes: knownBytes)
  }
}
