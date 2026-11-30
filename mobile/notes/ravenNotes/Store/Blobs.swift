import Foundation

struct BlobError: Error, LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

/// The local blob cache, mirroring the server's key layout (`files/{id}/…`).
/// Port of the `BlobStore` interface in
/// the former TypeScript engine's `adapter.ts`; the sync engine only ever talks
/// to this, so tests swap in an in-memory one.
protocol BlobStore: Sendable {
  func has(_ rel: String) -> Bool
  /// Download a remote URL into the cache at `rel`.
  func download(from url: String, to rel: String) async throws
  func writeBytes(_ rel: String, _ bytes: Data) throws
  func readBytes(_ rel: String) -> Data?
  /// PUT the cached blob at `rel` to `url` (raw bytes).
  func upload(_ rel: String, to url: String, contentType: String) async throws
  /// A file URL the UI can render directly.
  func localUrl(_ rel: String) -> URL
  func remove(_ rel: String) throws
}

/// Plain files under the app's Documents/ (file bytes run to MBs, so not
/// SQLite BLOBs). The api token goes on a transfer only when the URL is on
/// our own API (`ApiAuth.headers(token:for:base:)`), never to a presigned
/// object-store URL. `session` is injectable so tests never touch a server.
struct FileBlobStore: BlobStore {
  let root: URL
  var session: URLSession = .shared
  var token: @Sendable () -> String? = { ApiTokenStore.read() }
  /// The API base at call time (Settings can change it).
  var baseUrl: @Sendable () -> String

  private var files: FileManager { .default }

  func localUrl(_ rel: String) -> URL { root.appendingPathComponent(rel) }

  func has(_ rel: String) -> Bool { files.fileExists(atPath: localUrl(rel).path) }

  private func prepare(_ destination: URL) throws {
    try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
  }

  func writeBytes(_ rel: String, _ bytes: Data) throws {
    let destination = localUrl(rel)
    try prepare(destination)
    try bytes.write(to: destination, options: .atomic)
  }

  func readBytes(_ rel: String) -> Data? { try? Data(contentsOf: localUrl(rel)) }

  func remove(_ rel: String) throws {
    let target = localUrl(rel)
    if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
  }

  private func headers(for url: URL) -> [String: String] {
    guard let base = URL(string: baseUrl()) else { return [:] }
    return ApiAuth.headers(token: token(), for: url, base: base)
  }

  func download(from url: String, to rel: String) async throws {
    guard let remote = URL(string: url) else { throw BlobError(message: "blob download failed (0): \(url)") }
    var request = URLRequest(url: remote)
    for (name, value) in headers(for: remote) { request.setValue(value, forHTTPHeaderField: name) }
    let (location, response) = try await session.download(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
      try? files.removeItem(at: location)
      throw BlobError(message: "blob download failed (\(status)): \(url)")
    }
    let destination = localUrl(rel)
    try prepare(destination)
    try files.moveItem(at: location, to: destination)
  }

  func upload(_ rel: String, to url: String, contentType: String) async throws {
    guard let remote = URL(string: url) else { throw BlobError(message: "blob upload failed (0): \(url)") }
    var request = URLRequest(url: remote)
    request.httpMethod = "PUT"
    request.setValue(contentType, forHTTPHeaderField: "Content-Type")
    for (name, value) in headers(for: remote) { request.setValue(value, forHTTPHeaderField: name) }
    let (_, response) = try await session.upload(for: request, fromFile: localUrl(rel))
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
      throw BlobError(message: "blob upload failed (\(status)): \(url)")
    }
  }
}
