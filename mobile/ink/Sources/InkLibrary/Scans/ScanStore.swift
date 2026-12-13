import Foundation
import InkCore

/// One scan in the library's "scanned pages" pool.
public struct ScanItem: Codable, Equatable, Hashable, Identifiable {
  public let id: UUID
  /// When its scan session finished: every page of one session shares it, so a batch stays together, the newest batch first.
  public let createdAt: Date
  /// Its place inside the session (0-based).
  public let page: Int
  /// Pixel size of the stored JPEG.
  public let width: Int
  public let height: Int

  public init(id: UUID = UUID(), createdAt: Date, page: Int, width: Int, height: Int) {
    self.id = id
    self.createdAt = createdAt
    self.page = page
    self.width = width
    self.height = height
  }

  public var aspect: Double { height > 0 ? Double(width) / Double(height) : PageSize.standard.x / PageSize.standard.y }
}

public protocol ScanStoreObserver: AnyObject {
  func scanStoreDidChange(_ store: ScanStore)
}

/// Every scan not yet added to a notebook (the scan inbox): JPEGs under `<root>/scans/<id>.jpg` and a small index (`index.json`) saying which are scans and in what order. Local to this device
/// on purpose: a scan reaches the server only as a page of a notebook (the PDF asset that page is drawn from syncs with the notebook, as any PDF's does),
/// and this pool stays out of the notebooks' sync. Deleting a scan never touches pages already made from it (they hold their own copy).
///
/// The images are written before the index names them (a crash leaves an unlisted file, which the next open removes); an index that cannot be read is
/// rebuilt from the images, never read as "no scans".
public final class ScanStore {
  public let directory: URL
  public let observers = ObserverList<ScanStoreObserver>()
  private let lock = NSLock()
  private var list: [ScanItem] = []
  private let now: () -> Date
  private let fm = FileManager.default

  private struct Index: Codable {
    var version = 1
    var scans: [ScanItem] = []
  }

  public init(root: URL, now: @escaping () -> Date = Date.init) {
    directory = root.appendingPathComponent("scans", isDirectory: true)
    self.now = now
    load()
  }

  /// Newest session first; inside a session, page order.
  public var items: [ScanItem] { lock.lock(); defer { lock.unlock() }; return list }

  public func item(_ id: UUID) -> ScanItem? { items.first { $0.id == id } }

  public func url(for item: ScanItem) -> URL { directory.appendingPathComponent(item.id.uuidString.lowercased() + ".jpg") }

  public func data(for item: ScanItem) throws -> Data { try Data(contentsOf: url(for: item)) }

  // MARK: Writing

  /// Keeps the pages of one scan session; returns them as items. Nothing is left behind when a write fails.
  @discardableResult
  public func add(_ pages: [ScannedPage]) throws -> [ScanItem] {
    guard !pages.isEmpty else { return [] }
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let stamp = now()
    var added: [ScanItem] = []
    do {
      for (number, page) in pages.enumerated() {
        let item = ScanItem(createdAt: stamp, page: number, width: page.width, height: page.height)
        try page.jpeg.write(to: url(for: item), options: .atomic)
        added.append(item)
      }
      try save(Self.sorted(items + added))
    } catch {
      for item in added { try? fm.removeItem(at: url(for: item)) }
      throw error
    }
    notify()
    return added
  }

  /// These scans became pages of a notebook (which holds its own copy): they leave the inbox and their files go. A scan stays here until that happens
  /// or someone discards it, so nothing scanned is lost on the way to a notebook.
  public func markAppended(_ ids: [UUID]) throws {
    for id in ids { try delete(id) }
  }

  /// Removes a scan and its file. Pages already made from it keep their own copy.
  public func delete(_ id: UUID) throws {
    guard let item = item(id) else { return }
    try save(items.filter { $0.id != id })
    try? fm.removeItem(at: url(for: item))
    notify()
  }

  // MARK: Index

  private var indexURL: URL { directory.appendingPathComponent("index.json") }

  private func load() {
    var index = Index()
    if fm.fileExists(atPath: indexURL.path) {
      guard let data = try? Data(contentsOf: indexURL), let decoded = try? Self.decoder.decode(Index.self, from: data) else {
        list = Self.sorted(recoverFromImages())
        return
      }
      index = decoded
    }
    // The index may name files that are gone, and the folder may hold images an interrupted add never listed: keep what exists, drop the rest.
    let present = index.scans.filter { fm.fileExists(atPath: url(for: $0).path) }
    let listed = Set(present.map { $0.id.uuidString.lowercased() + ".jpg" })
    for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".jpg") && !listed.contains(name) {
      try? fm.removeItem(at: directory.appendingPathComponent(name))
    }
    list = Self.sorted(present)
    if present.count != index.scans.count { try? save(list) }
  }

  /// Every `<uuid>.jpg` as a scan of its own session (the file's date); its pixel size is read from the JPEG's header.
  private func recoverFromImages() -> [ScanItem] {
    ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasSuffix(".jpg") }.compactMap { name in
      guard let id = UUID(uuidString: String(name.dropLast(4))), let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
            let size = JPEGHeader.size(of: data) else { return nil }
      let created = (try? fm.attributesOfItem(atPath: directory.appendingPathComponent(name).path)[.creationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
      return ScanItem(id: id, createdAt: created, page: 0, width: size.width, height: size.height)
    }
  }

  private func save(_ new: [ScanItem]) throws {
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    try Self.encoder.encode(Index(scans: new)).write(to: indexURL, options: .atomic)
    lock.lock(); list = new; lock.unlock()
  }

  private func notify() {
    if Thread.isMainThread { observers.notify { $0.scanStoreDidChange(self) } } else {
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.observers.notify { $0.scanStoreDidChange(self) }
      }
    }
  }

  static func sorted(_ list: [ScanItem]) -> [ScanItem] {
    list.sorted { $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.page < $1.page }
  }

  private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }()
  private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()
}

/// The pixel size of a JPEG, read from its start-of-frame marker (no image framework: this layer is Foundation only).
enum JPEGHeader {
  static func size(of data: Data) -> (width: Int, height: Int)? {
    let b = [UInt8](data.prefix(1 << 16))
    guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
    var i = 2
    while i + 9 < b.count {
      guard b[i] == 0xFF else { i += 1; continue }
      let marker = b[i + 1]
      if marker == 0xFF { i += 1; continue }
      if marker == 0xD8 || (0xD0...0xD7).contains(marker) || marker == 0x01 { i += 2; continue }
      let length = Int(b[i + 2]) << 8 | Int(b[i + 3])
      if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC {
        let height = Int(b[i + 5]) << 8 | Int(b[i + 6]), width = Int(b[i + 7]) << 8 | Int(b[i + 8])
        return width > 0 && height > 0 ? (width, height) : nil
      }
      i += 2 + length
    }
    return nil
  }
}
