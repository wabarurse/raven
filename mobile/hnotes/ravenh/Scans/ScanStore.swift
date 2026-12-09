import Combine
import Foundation
import ImageIO
import UIKit

/// One scanned page in the pool.
struct ScanItem: Identifiable, Codable, Equatable, Hashable {
  let id: String
  /// When its scan session finished (seconds since 1970). Every page of one
  /// session shares it, so a batch stays together, newest batch first.
  let createdAt: Double
  /// Its place inside the session (0-based): page 1 of a batch lists first.
  let page: Int
  /// Pixel size of the stored JPEG.
  let width: Int
  let height: Int

  var aspectRatio: Double { height > 0 ? Double(width) / Double(height) : CanvasConstants.pageAspectRatio }
}

/// The pool of scanned pages: JPEGs under `Documents/scans/<id>.jpg` and the
/// small index `Documents/scans/index.json` that says which of them are
/// scans and in what order. Local to this device on purpose: nothing here is
/// in hnotes.db, so nothing syncs, migrates or reaches the server; a scan
/// leaves the device only as a page background after an import (a copy, taken
/// through the same path as a PDF page). Deleting a scan never touches pages
/// that were imported from it.
///
/// The index is JSON rather than a table in hnotes.db: the pool must stay out
/// of the synced schema, and a file next to the images it describes is
/// wiped, backed up and restored together with them (`-RAVENH_RESET` clears
/// all of Documents). The images are written before the index names them, so
/// a crash leaves at most an unlisted file, which the next launch removes.
@MainActor
final class ScanStore: ObservableObject {
  /// The longest side of a stored scan, in pixels (≈ 200 dpi on Letter). The
  /// PDF import rasterises at 150 dpi (1650 px on Letter), so a scan stays at
  /// least as sharp as an imported PDF page at the size the page shows it.
  static let maxSide: CGFloat = 2200
  static let jpegQuality: CGFloat = 0.85

  private struct Index: Codable {
    var version = 1
    var scans: [ScanItem] = []
  }

  let directory: URL
  /// Newest session first; inside a session, page order.
  @Published private(set) var items: [ScanItem] = []

  private let now: () -> Date
  private let files = FileManager.default

  init(root: URL, now: @escaping () -> Date = Date.init) {
    directory = root.appendingPathComponent("scans", isDirectory: true)
    self.now = now
    load()
  }

  private var indexUrl: URL { directory.appendingPathComponent("index.json") }

  func url(for item: ScanItem) -> URL { directory.appendingPathComponent("\(item.id).jpg") }
  /// The file URL as a string, the key `BlobThumbnail` / `ThumbnailProvider` take.
  func thumbnailKey(for item: ScanItem) -> String { url(for: item).absoluteString }
  func item(_ id: String) -> ScanItem? { items.first { $0.id == id } }

  // MARK: Writes

  /// Stores the pages of one scan session. The JPEG encoding runs off the
  /// main thread. Throws (and leaves no files behind) when anything fails.
  @discardableResult
  func add(_ images: [UIImage]) async throws -> [ScanItem] {
    guard !images.isEmpty else { return [] }
    let stamp = now().timeIntervalSince1970
    let directory = directory
    let added = try await Task.detached(priority: .userInitiated) { () throws -> [ScanItem] in
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      var written: [ScanItem] = []
      do {
        for (page, image) in images.enumerated() {
          let id = UUID().uuidString.lowercased()
          let (width, height) = try autoreleasepool { () throws -> (Int, Int) in
            let (data, width, height) = try Self.encode(image)
            try data.write(to: directory.appendingPathComponent("\(id).jpg"), options: .atomic)
            return (width, height)
          }
          written.append(ScanItem(id: id, createdAt: stamp, page: page, width: width, height: height))
        }
      } catch {
        for item in written { try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(item.id).jpg")) }
        throw error
      }
      return written
    }.value
    do {
      try save(Self.sorted(items + added))
    } catch {
      for item in added { try? files.removeItem(at: url(for: item)) }
      throw error
    }
    return added
  }

  /// Removes a scan and its file. Pages already imported keep their own copy.
  func delete(_ id: String) throws {
    guard let item = item(id) else { return }
    let remaining = items.filter { $0.id != id }
    try save(remaining)
    try? files.removeItem(at: url(for: item))
  }

  // MARK: Index

  private func load() {
    var index = Index()
    if files.fileExists(atPath: indexUrl.path) {
      // An index that is there but unreadable (data protection before first
      // unlock, a damaged write, a format this build cannot read) must not
      // read as "no scans": the cleanup below would delete every image. The
      // pool is rebuilt from the images instead (and written back on the next add).
      guard let data = try? Data(contentsOf: indexUrl), let decoded = try? JSONDecoder().decode(Index.self, from: data) else {
        NSLog("[ravenh] scans/index.json unreadable: rebuilding the pool from its images")
        items = Self.sorted(recoverFromImages())
        return
      }
      index = decoded
    }
    // The index may name files that are gone, and the folder may hold images
    // an interrupted add never listed: keep what exists, drop the rest.
    let present = index.scans.filter { files.fileExists(atPath: url(for: $0).path) }
    let listed = Set(present.map { "\($0.id).jpg" })
    for name in (try? files.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".jpg") && !listed.contains(name) {
      try? files.removeItem(at: directory.appendingPathComponent(name))
    }
    items = Self.sorted(present)
    if present.count != index.scans.count { try? save(items) }
  }

  /// Every `<id>.jpg` in the folder as a scan of its own session (the file's
  /// creation date), its pixel size read from the JPEG header.
  private func recoverFromImages() -> [ScanItem] {
    let names = (try? files.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.filter { $0.hasSuffix(".jpg") }.compactMap { name in
      let file = directory.appendingPathComponent(name)
      guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int,
            let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
      let created = (try? files.attributesOfItem(atPath: file.path)[.creationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
      return ScanItem(id: String(name.dropLast(4)), createdAt: created.timeIntervalSince1970, page: 0, width: width, height: height)
    }
  }

  private func save(_ list: [ScanItem]) throws {
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let data = try JSONEncoder().encode(Index(scans: list))
    try data.write(to: indexUrl, options: .atomic)
    items = list
  }

  nonisolated static func sorted(_ list: [ScanItem]) -> [ScanItem] {
    list.sorted { a, b in a.createdAt != b.createdAt ? a.createdAt > b.createdAt : a.page < b.page }
  }

  // MARK: Encoding

  /// Longest side capped at `maxSide`, opaque, JPEG at 0.85. Returns the
  /// bytes and the stored pixel size.
  nonisolated static func encode(_ image: UIImage) throws -> (Data, Int, Int) {
    let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    guard pixels.width >= 1, pixels.height >= 1 else { throw BlobError(message: "this scan is empty.") }
    let ratio = min(1, maxSide / max(pixels.width, pixels.height))
    let target = CGSize(width: max(1, (pixels.width * ratio).rounded()), height: max(1, (pixels.height * ratio).rounded()))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let drawn = UIGraphicsImageRenderer(size: target, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
    guard let data = drawn.jpegData(compressionQuality: jpegQuality) else { throw BlobError(message: "could not encode this scan.") }
    return (data, Int(target.width), Int(target.height))
  }
}
