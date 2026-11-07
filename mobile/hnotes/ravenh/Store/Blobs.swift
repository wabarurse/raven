import Foundation

/// Blob keys, relative to the store root and identical to the server's MinIO
/// keys (sync_service.go drawingKey/previewKey/backgroundKey/pageImageKey), so
/// the sync client derives an upload key from a local path with zero mapping:
///
///   hnotes/{hnoteId}/pages/{pageId}/drawing
///   hnotes/{hnoteId}/pages/{pageId}/preview.png
///   hnotes/{hnoteId}/pages/{pageId}/background.png
///   hnotes/{hnoteId}/pages/{pageId}/images/{imageId}.png
enum HnotePaths {
  static let root = "hnotes"
  static func drawing(_ hnoteId: String, _ pageId: String) -> String { "\(root)/\(hnoteId)/pages/\(pageId)/drawing" }
  static func preview(_ hnoteId: String, _ pageId: String) -> String { "\(root)/\(hnoteId)/pages/\(pageId)/preview.png" }
  static func background(_ hnoteId: String, _ pageId: String) -> String { "\(root)/\(hnoteId)/pages/\(pageId)/background.png" }
  static func image(_ hnoteId: String, _ pageId: String, _ imageId: String) -> String { "\(root)/\(hnoteId)/pages/\(pageId)/images/\(imageId).png" }
  static func pageDir(_ hnoteId: String, _ pageId: String) -> String { "\(root)/\(hnoteId)/pages/\(pageId)" }
  static func hnoteDir(_ hnoteId: String) -> String { "\(root)/\(hnoteId)" }
}

struct BlobError: Error, LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

/// Plain files under the app's Documents/ (not SQLite BLOBs — drawings run to
/// MBs). Port of the Capacitor app's `HnoteBlobs` seam + TwozeroNative blob
/// methods. `session` is injectable so tests never touch a real server.
struct HnoteBlobs {
  let root: URL
  var session: URLSession = .shared
  private let files = FileManager.default

  init(root: URL, session: URLSession = .shared) {
    self.root = root
    self.session = session
  }

  /// Absolute file URL for a rel key.
  func url(_ rel: String) -> URL {
    root.appendingPathComponent(rel)
  }

  /// file:// URL string with a ?v= cache-buster derived from updated_at, so
  /// consumers that key caches on the URL string see a new URL when the blob is
  /// rewritten in place. `BlobLoader` strips the query before touching disk.
  func versionedUrl(_ rel: String, _ version: String) -> String {
    let encoded = version.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? version
    return "\(url(rel).absoluteString)?v=\(encoded)"
  }

  func exists(_ rel: String) -> Bool {
    files.fileExists(atPath: url(rel).path)
  }

  private func prepare(_ destination: URL) throws {
    try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
  }

  /// Move (or copy) an absolute file URL — a temp export, a picked file — into the store at `rel`.
  func importFile(from source: URL, rel: String, copy: Bool) throws {
    let destination = url(rel)
    try prepare(destination)
    if copy {
      try files.copyItem(at: source, to: destination)
    } else {
      try files.moveItem(at: source, to: destination)
    }
  }

  /// Remove a file or a whole directory (missing is fine).
  func remove(_ rel: String) throws {
    let target = url(rel)
    if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
  }

  /// Move a file or directory within the store (missing source is fine).
  func rename(from: String, to: String) throws {
    let source = url(from)
    guard files.fileExists(atPath: source.path) else { return }
    let destination = url(to)
    try prepare(destination)
    try files.moveItem(at: source, to: destination)
  }

  /// Copy a file within the store; false when the source is missing.
  @discardableResult
  func copy(from: String, to: String) throws -> Bool {
    let source = url(from)
    guard files.fileExists(atPath: source.path) else { return false }
    let destination = url(to)
    try prepare(destination)
    try files.copyItem(at: source, to: destination)
    return true
  }

  /// Download a server blob to `rel`, throwing on a non-2xx reply. `headers`
  /// (the api token, for our own API only) go on the wire verbatim.
  func download(_ remote: URL, rel: String, headers: [String: String] = [:]) async throws {
    var request = URLRequest(url: remote)
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    let (location, response) = try await session.download(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
      try? files.removeItem(at: location)
      throw BlobError(message: "blob download failed (\(status)): \(remote.absoluteString)")
    }
    let destination = url(rel)
    try prepare(destination)
    try files.moveItem(at: location, to: destination)
  }

  /// PUT the stored bytes (a missing file is skipped — the row outlived its
  /// blob, nothing to upload), throwing on a non-2xx reply.
  func upload(_ remote: URL, rel: String, contentType: String = "application/octet-stream", headers: [String: String] = [:]) async throws {
    let source = url(rel)
    guard files.fileExists(atPath: source.path) else { return }
    var request = URLRequest(url: remote)
    request.httpMethod = "PUT"
    request.setValue(contentType, forHTTPHeaderField: "Content-Type")
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    let (_, response) = try await session.upload(for: request, fromFile: source)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
      throw BlobError(message: "blob upload failed (\(status)): \(remote.absoluteString)")
    }
  }
}
