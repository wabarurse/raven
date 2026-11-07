import Foundation
import XCTest
@testable import ravenh

/// One request the mock server saw.
struct MockRequest {
  let method: String
  let url: String
  let body: Data
  /// The request's `Authorization` header, so a test can prove the api token was sent (or not).
  var authorization: String? = nil
  var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
  var text: String { String(decoding: body, as: UTF8.self) }
}

struct MockReply {
  var status = 200
  var body = Data()
  static func json(_ object: Any, status: Int = 200) -> MockReply {
    MockReply(status: status, body: try! JSONSerialization.data(withJSONObject: object))
  }
  static func data(_ body: Data, status: Int = 200) -> MockReply { MockReply(status: status, body: body) }
  static func text(_ text: String, status: Int = 200) -> MockReply { MockReply(status: status, body: Data(text.utf8)) }
}

/// In-process stand-in for the Go API: every request the sync client makes
/// (JSON calls, blob uploads, blob downloads) goes through a URLSession whose
/// only protocol is this class, so no bytes ever leave the process. The handler
/// runs synchronously on the protocol's queue; `recorded` is what it saw.
final class MockServer: URLProtocol {
  nonisolated(unsafe) static var handler: ((MockRequest) -> MockReply)?
  nonisolated(unsafe) static var recorded: [MockRequest] = []
  private static let lock = NSLock()

  static func reset() {
    lock.lock(); defer { lock.unlock() }
    handler = nil
    recorded = []
  }

  static func record(_ request: MockRequest) -> MockReply {
    lock.lock(); defer { lock.unlock() }
    recorded.append(request)
    return handler?(request) ?? MockReply(status: 500, body: Data("no handler".utf8))
  }

  static var session: URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockServer.self]
    return URLSession(configuration: config)
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let body = request.httpBody ?? Self.drain(request.httpBodyStream)
    let reply = Self.record(MockRequest(method: request.httpMethod ?? "GET", url: request.url?.absoluteString ?? "", body: body, authorization: request.value(forHTTPHeaderField: "Authorization")))
    let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: reply.body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}

  /// Upload tasks hand the file over as a stream, not as httpBody.
  private static func drain(_ stream: InputStream?) -> Data {
    guard let stream else { return Data() }
    stream.open(); defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while stream.hasBytesAvailable {
      let read = stream.read(&buffer, maxLength: buffer.count)
      if read <= 0 { break }
      data.append(buffer, count: read)
    }
    return data
  }
}

/// A full local stack in a temp directory: the real SQLite wrapper, the
/// real migrations, the real blob store, the real repo and sync client, with
/// the mock session standing in for the network.
final class TestStack {
  let root: URL
  let db: SQLiteDatabase
  let blobs: HnoteBlobs
  let repo: HnoteRepo
  let sync: HnoteSyncClient
  let repairs: [String]

  init(dbName: String = "SQLite/hnotes.db", token: String? = nil, prepare: ((SQLiteDatabase) throws -> Void)? = nil) throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let dbUrl = root.appendingPathComponent(dbName)
    try FileManager.default.createDirectory(at: dbUrl.deletingLastPathComponent(), withIntermediateDirectories: true)
    db = try SQLiteDatabase(url: dbUrl)
    try prepare?(db)
    repairs = try HnoteSchema.migrate(db)
    blobs = HnoteBlobs(root: root, session: MockServer.session)
    repo = HnoteRepo(db: db, blobs: blobs)
    // A fixed token (or none): the tests never touch the Keychain.
    sync = HnoteSyncClient(db: db, blobs: blobs, session: MockServer.session, token: { token })
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  /// A temp export like the canvas writes.
  func tempFile(_ name: String, _ body: String) throws -> URL {
    let url = root.appendingPathComponent("tmp/\(name)")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(body.utf8).write(to: url)
    return url
  }

  func abs(_ rel: String) -> URL { root.appendingPathComponent(rel) }
  func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: abs(rel).path) }

  /// Contents of a stored blob addressed by its (possibly ?v=-suffixed) file URL string.
  func contents(ofUrl string: String?) -> String? {
    guard let string, let url = URL(string: string) else { return nil }
    return try? String(contentsOf: url.withoutQuery, encoding: .utf8)
  }

  var userVersion: Int { db.userVersion }

  /// `sqlite_master` rows: the shape of the schema, for equality across dbs.
  func schema() throws -> [String] {
    try db.all("SELECT type, name, sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY type, name")
      .map { "\($0.string("type")) \($0.string("name")) \($0.string("sql"))" }
  }
}

extension URL {
  var withoutQuery: URL {
    var parts = URLComponents(url: self, resolvingAgainstBaseURL: false)!
    parts.query = nil
    return parts.url!
  }
}

let api = URL(string: "http://api.test")!
