import XCTest
@testable import ravenNotes

/// The real transport (`ApiClient`, `FileBlobStore`) over an in-process
/// URLSession: the bearer token on every call to our API and on nothing
/// else, the reply envelope, and how failures are told apart.
final class TransportTests: XCTestCase {
  private let base = "http://127.0.0.1:9"
  private var root: URL!

  override func setUp() {
    MockServer.reset()
    root = FileManager.default.temporaryDirectory.appendingPathComponent("raven-transport-\(UUID().uuidString)")
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
  }

  private func client(token: String? = "secret") -> ApiClient {
    ApiClient(session: MockServer.session, token: { token }, baseUrl: { [base] in base })
  }

  private func blobs(token: String? = "secret") -> FileBlobStore {
    FileBlobStore(root: root, session: MockServer.session, token: { token }, baseUrl: { [base] in base })
  }

  func testEveryApiCallCarriesTheBearerToken() async throws {
    MockServer.handler = { _ in .json(["data": ["cursor": "1", "notes": [], "files": []]]) }
    let pulled = try await client().fetch(PullResponse.self, "/api/sync/pull?cursor=0")
    XCTAssertEqual(pulled.cursor, "1")
    _ = try await client().send(method: "POST", path: "/api/sync/push", body: Data("{}".utf8))
    XCTAssertEqual(MockServer.recorded.map(\.url), ["\(base)/api/sync/pull?cursor=0", "\(base)/api/sync/push"])
    XCTAssertEqual(MockServer.recorded.map(\.authorization), ["Bearer secret", "Bearer secret"])
    XCTAssertEqual(MockServer.recorded[1].method, "POST")
    XCTAssertEqual(MockServer.recorded[1].headers["Content-Type"], "application/json")
  }

  func testNoTokenSendsNoAuthorizationHeader() async throws {
    MockServer.handler = { _ in .json(["data": [:] as [String: Any]]) }
    _ = try await client(token: nil).send(method: "GET", path: "/api/sync/pull?cursor=0", body: nil)
    XCTAssertEqual(MockServer.recorded.count, 1)
    XCTAssertNil(MockServer.recorded[0].authorization)
  }

  func testA401IsATokenRejectionAndOtherFailuresAreNot() async {
    func failure(_ reply: MockReply) async -> Error? {
      MockServer.handler = { _ in reply }
      do { _ = try await client().send(method: "GET", path: "/api/sync/pull?cursor=0", body: nil); return nil } catch { return error }
    }
    let rejected = await failure(.json(["error": ["code": "UNAUTHORIZED"]], status: 401))
    XCTAssertTrue(rejected.map(ApiAuth.isTokenRejected) ?? false)
    XCTAssertEqual(rejected?.localizedDescription, ApiAuth.rejectedMessage)

    let coded = await failure(.json(["code": "UNAUTHORIZED", "message": "no"], status: 403))
    XCTAssertTrue(coded.map(ApiAuth.isTokenRejected) ?? false)

    let server = await failure(.json(["code": "INTERNAL", "message": "boom"], status: 500))
    XCTAssertEqual(server?.localizedDescription, "boom")
    XCTAssertFalse(server.map(ApiAuth.isTokenRejected) ?? true)

    let plain = await failure(.text("404 page not found", status: 404))
    XCTAssertEqual((plain as? ApiError)?.status, 404)
    XCTAssertTrue(plain?.localizedDescription.contains("\(base)/api/sync/pull") ?? false, "a non-JSON failure names the URL")
  }

  func testBlobTransfersSendTheTokenToOurApiOnly() async throws {
    MockServer.handler = { _ in MockReply(status: 200, body: Data("bytes".utf8)) }
    let store = blobs()
    try await store.download(from: "\(base)/api/files/f1/content", to: "files/f1/original.png")
    try await store.download(from: "http://minio.internal:9000/bucket/files/f2/original.pdf?X-Amz-Signature=abc", to: "files/f2/original.pdf")
    // Same prefix, another origin (port 90, not 9): the match is on the whole origin.
    try await store.download(from: "\(base)0/api/files/f3/content", to: "files/f3/original.bin")
    try await store.upload("files/f1/original.png", to: "\(base)/api/sync/files/f1/blob?ext=png&mime=image%2Fpng", contentType: "image/png")

    XCTAssertEqual(MockServer.recorded.map(\.authorization), ["Bearer secret", nil, nil, "Bearer secret"])
    XCTAssertEqual(store.readBytes("files/f1/original.png"), Data("bytes".utf8))
    let upload = MockServer.recorded[3]
    XCTAssertEqual(upload.method, "PUT")
    XCTAssertEqual(upload.headers["Content-Type"], "image/png")
    XCTAssertEqual(upload.body, Data("bytes".utf8))
  }

  func testAFailedBlobTransferNamesItsStatusAndCachesNothing() async {
    MockServer.handler = { _ in MockReply(status: 401) }
    let store = blobs()
    do {
      try await store.download(from: "\(base)/api/files/f1/content", to: "files/f1/original.png")
      XCTFail("a 401 must throw")
    } catch {
      XCTAssertTrue(ApiAuth.isTokenRejected(error))
    }
    XCTAssertFalse(store.has("files/f1/original.png"))
  }

  func testTheBlobCacheWritesReadsAndRemoves() throws {
    let store = blobs()
    XCTAssertFalse(store.has("files/a/original.png"))
    try store.writeBytes("files/a/original.png", Data([1, 2, 3]))
    try store.writeBytes("files/a/original.png", Data([4]))
    XCTAssertTrue(store.has("files/a/original.png"))
    XCTAssertEqual(store.readBytes("files/a/original.png"), Data([4]))
    XCTAssertEqual(store.localUrl("files/a/original.png").path, root.appendingPathComponent("files/a/original.png").path)
    try store.remove("files/a/original.png")
    try store.remove("files/a/original.png")
    XCTAssertFalse(store.has("files/a/original.png"))
  }

  func testTheTokenLivesInTheKeychain() {
    let before = ApiTokenStore.read()
    defer { ApiTokenStore.write(before) }
    XCTAssertTrue(ApiTokenStore.write("  abc123 \n"))
    XCTAssertEqual(ApiTokenStore.read(), "abc123")
    XCTAssertEqual(ApiAuth.headers(token: ApiTokenStore.read()), ["Authorization": "Bearer abc123"])
    ApiTokenStore.write(nil)
    XCTAssertNil(ApiTokenStore.read())
    XCTAssertEqual(ApiAuth.headers(token: ApiTokenStore.read()), [:])
  }

  func testEncodeURIComponentMatchesJavaScript() {
    XCTAssertEqual(SyncEngine.encodeURIComponent("a b/c?d=é&e+f"), "a%20b%2Fc%3Fd%3D%C3%A9%26e%2Bf")
    XCTAssertEqual(SyncEngine.encodeURIComponent("AZaz09-_.!~*'()"), "AZaz09-_.!~*'()")
    XCTAssertEqual(SyncEngine.extFromUrl("http://x/bucket/files/f/original.PDF?sig=1"), "pdf")
    XCTAssertEqual(SyncEngine.extFromUrl("http://x/api/files/f/content"), "bin")
  }
}
