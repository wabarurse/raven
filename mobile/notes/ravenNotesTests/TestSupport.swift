import Foundation
import XCTest
@testable import ravenNotes

// MARK: - Golden files

/// Expectations generated from the TypeScript originals under shared/:
/// `mobile/notes/golden` (scripts/notes-swift-golden) and the terminal app's
/// `tui/golden` (scripts/tui-golden). Read from the checkout the tests were
/// built from (the simulator shares the Mac's file system).
enum Golden {
  static let repo = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  static func json(_ relative: String, file: StaticString = #filePath, line: UInt = #line) throws -> Any {
    let url = repo.appendingPathComponent(relative)
    guard let data = try? Data(contentsOf: url) else {
      XCTFail("golden file missing: \(relative)", file: file, line: line)
      throw CocoaError(.fileNoSuchFile)
    }
    return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
  }

  static func notes(_ name: String) throws -> Any { try json("mobile/notes/golden/\(name)") }
  static func tui(_ name: String) throws -> Any { try json("tui/golden/\(name)") }
}

/// JSON values compared the way the two sides produce them: a missing key and
/// an explicit null are the same thing (SQLite NULL columns, optional wire
/// fields), numbers compare by value.
enum JSONDiff {
  static func normalize(_ value: Any) -> Any {
    switch value {
    case let dict as [String: Any]:
      return dict.compactMapValues { $0 is NSNull ? nil : normalize($0) }
    case let array as [Any]:
      return array.map(normalize)
    default:
      return value
    }
  }

  /// The first difference as "path: expected … got …", or nil when equal.
  static func first(_ expected: Any, _ actual: Any, path: String = "$") -> String? {
    let expected = normalize(expected), actual = normalize(actual)
    if let a = expected as? [String: Any], let b = actual as? [String: Any] {
      for key in Set(a.keys).union(b.keys).sorted() {
        guard let left = a[key] else { return "\(path).\(key): unexpected \(describe(b[key]!))" }
        guard let right = b[key] else { return "\(path).\(key): missing, expected \(describe(left))" }
        if let diff = first(left, right, path: "\(path).\(key)") { return diff }
      }
      return nil
    }
    if let a = expected as? [Any], let b = actual as? [Any] {
      if a.count != b.count { return "\(path): expected \(a.count) items, got \(b.count): \(describe(b))" }
      for (index, pair) in zip(a, b).enumerated() {
        if let diff = first(pair.0, pair.1, path: "\(path)[\(index)]") { return diff }
      }
      return nil
    }
    if let a = expected as? NSNumber, let b = actual as? NSNumber { return a == b ? nil : "\(path): expected \(a), got \(b)" }
    if let a = expected as? String, let b = actual as? String { return a == b ? nil : "\(path): expected \(describe(a)), got \(describe(b))" }
    if expected is NSNull, actual is NSNull { return nil }
    return "\(path): expected \(describe(expected)), got \(describe(actual))"
  }

  static func describe(_ value: Any) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]) else { return "\(value)" }
    return String(String(decoding: data, as: UTF8.self).prefix(400))
  }
}

func XCTAssertJSONEqual(_ expected: Any, _ actual: Any, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
  if let diff = JSONDiff.first(expected, actual) { XCTFail("\(message()) \(diff)", file: file, line: line) }
}

// MARK: - A store in a temp dir

/// The same stack the app builds, in a throwaway directory, with a scripted
/// server: nothing here can reach a network.
final class TestStack {
  let root: URL
  let db: SQLiteDatabase
  let server = ScriptedServer()
  let clock: EngineClock
  let repo: NotesRepo
  let engine: SyncEngine
  let status = SyncStatusStore()
  private let ids = Shared(0)

  static let base = "http://127.0.0.1:9"
  static func uuid(_ n: Int) -> String { "00000000-0000-4000-8000-" + String(repeating: "0", count: 12 - String(n).count) + String(n) }

  init(now: @escaping () -> Date = Date.init) throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("raven-notes-tests-\(UUID().uuidString)")
    db = try SQLiteDatabase(url: AppConfig.databaseUrl(in: root))
    try NotesSchema.migrate(db)
    server.db = db
    clock = EngineClock(now: now)
    let ids = ids
    let next: @Sendable () -> String = { ids.value += 1; return TestStack.uuid(ids.value) }
    repo = NotesRepo(db: db, blobs: server, clock: clock, newUUID: next)
    engine = SyncEngine(db: db, blobs: server, api: server, clock: clock, status: status, baseUrl: { TestStack.base }, newUUID: next)
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  func insert(_ table: String, _ rows: [[String: Any]]) throws {
    for row in rows {
      let columns = row.keys.sorted()
      try db.run("INSERT INTO \(table) (\(columns.joined(separator: ", "))) VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")))",
                 columns.map { row[$0] is NSNull ? nil : row[$0] })
    }
  }

  /// Every column of every row, as JSON (NULL columns absent).
  func dump(_ sql: String) throws -> [[String: Any]] { try db.all(sql).map(\.values) }
}

/// The Go API and the blob cache, scripted: JSON calls answer from `replies`
/// in order, blob transfers succeed unless `blobFail` matches their URL, and
/// everything that would have gone on the wire is recorded in `requests`.
/// The same script format as scripts/notes-swift-golden/sync.ts.
final class ScriptedServer: ApiTransport, BlobStore, @unchecked Sendable {
  private let lock = NSLock()
  var db: SQLiteDatabase?
  private var log: [[String: Any]] = []
  private var queue: [[String: Any]] = []
  private var failures: [(match: String, status: Int)] = []
  private var present: Set<String> = []
  private var bytes: [String: Data] = [:]

  var requests: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return log }
  var blobs: [String] { lock.lock(); defer { lock.unlock() }; return present.sorted() }
  var unusedReplies: Int { lock.lock(); defer { lock.unlock() }; return queue.count }

  func script(replies: [[String: Any]] = [], blobFail: [[String: Any]] = []) {
    lock.lock(); defer { lock.unlock() }
    log = []
    queue = replies
    failures = blobFail.map { ($0["match"] as? String ?? "", $0["status"] as? Int ?? 500) }
  }

  func seedBlobs(_ rels: [String]) {
    lock.lock(); defer { lock.unlock() }
    present.formUnion(rels)
  }

  // ApiTransport

  func send(method: String, path: String, body: Data?) async throws -> Data {
    let sent = body.flatMap { try? JSONSerialization.jsonObject(with: $0) }
    lock.lock()
    log.append(["method": method, "url": TestStack.base + path, "body": sent ?? NSNull()])
    let reply = queue.isEmpty ? nil : queue.removeFirst()
    lock.unlock()
    guard let reply else { throw ApiError(status: 0, message: "no reply scripted for \(path)") }
    for edit in reply["during"] as? [[String: Any]] ?? [] {
      try db?.run(edit["sql"] as? String ?? "", (edit["params"] as? [Any] ?? []).map { $0 is NSNull ? nil : $0 })
    }
    if reply["network"] as? Bool == true { throw ApiError(status: 0, message: "network error for \(path): Load failed") }
    let status = reply["status"] as? Int ?? 200
    guard (200..<300).contains(status) else {
      if status == 401 { throw ApiError(status: 401, message: ApiAuth.rejectedMessage, code: "UNAUTHORIZED") }
      let code = (reply["body"] as? [String: Any])?["code"] as? String
      throw ApiError(status: status, message: "\(status) for \(path)", code: code)
    }
    var data = reply["data"] as? [String: Any] ?? [:]
    // "$echo": the server took every row exactly as sent.
    if data["notes"] as? String == "$echo" { data["notes"] = (sent as? [String: Any])?["notes"] ?? [] }
    return try JSONSerialization.data(withJSONObject: ["data": data])
  }

  // BlobStore

  private func failure(_ url: String) -> Int? {
    failures.first { url.contains($0.match) }?.status
  }

  func has(_ rel: String) -> Bool { lock.lock(); defer { lock.unlock() }; return present.contains(rel) }

  func download(from url: String, to rel: String) async throws {
    lock.lock()
    log.append(["method": "GET", "url": url, "rel": rel])
    let failed = failure(url)
    if failed == nil { present.insert(rel) }
    lock.unlock()
    if let failed { throw BlobError(message: "blob download failed (\(failed)): \(url)") }
  }

  func writeBytes(_ rel: String, _ data: Data) throws {
    lock.lock(); defer { lock.unlock() }
    present.insert(rel)
    bytes[rel] = data
  }

  func readBytes(_ rel: String) -> Data? { lock.lock(); defer { lock.unlock() }; return bytes[rel] }

  func upload(_ rel: String, to url: String, contentType: String) async throws {
    lock.lock()
    log.append(["method": "PUT", "url": url, "rel": rel, "contentType": contentType])
    let failed = failure(url)
    lock.unlock()
    if let failed { throw BlobError(message: "blob upload failed (\(failed)): \(url)") }
  }

  func localUrl(_ rel: String) -> URL { URL(fileURLWithPath: "/" + rel) }

  func remove(_ rel: String) throws {
    lock.lock(); defer { lock.unlock() }
    present.remove(rel)
    bytes[rel] = nil
  }
}

// MARK: - URLSession stand-in for the real transport

struct MockRequest {
  let method: String
  let url: String
  let body: Data
  var headers: [String: String] = [:]
  var authorization: String? { headers["Authorization"] }
}

struct MockReply {
  var status = 200
  var body = Data()
  static func json(_ object: Any, status: Int = 200) -> MockReply {
    MockReply(status: status, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
  }
  static func text(_ text: String, status: Int = 200) -> MockReply { MockReply(status: status, body: Data(text.utf8)) }
}

/// In-process stand-in for the network under `ApiClient` / `FileBlobStore`:
/// every request goes through a URLSession whose only protocol is this class,
/// so no bytes leave the process.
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
    let reply = Self.record(MockRequest(method: request.httpMethod ?? "GET", url: request.url?.absoluteString ?? "", body: body, headers: request.allHTTPHeaderFields ?? [:]))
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
