import XCTest
import InkLibrary
@testable import InkImport

/// A transport that answers from a table and records every request: the proof the importer's server door sends nothing but GETs, with the token.
final class RecordingTransport: ApiTransport {
  var requests: [URLRequest] = []
  var answers: [String: (Int, Data)] = [:]
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    let path = request.url!.path
    let (code, data) = answers[path] ?? (404, Data())
    return (data, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
  }
}

final class ServerHnoteSourceTests: XCTestCase {
  func make(_ transport: RecordingTransport, token: String = "secret") -> ServerHnoteSource {
    let settings = SyncSettings(defaults: UserDefaults(suiteName: "import.test.\(UUID().uuidString)")!, tokens: MemoryTokenStore(token), isTestRun: true, testURL: "http://127.0.0.1:9")
    return ServerHnoteSource(settings: settings, transport: transport)
  }

  let snapshotJSON = """
  {"data":{"serverTime":"2026-12-14T10:00:00Z","hnotes":[{"id":"h1","title":"A","previewUrl":null,"isPinned":true,"layout":"infinite","createdAt":"2026-12-01T10:00:00.123456Z","updatedAt":"2026-12-02T10:00:00Z",
  "pages":[{"id":"p1","hnoteId":"h1","position":0,"drawingUrl":"http://x/d","previewUrl":null,"backgroundUrl":null,"template":"grid-dark","images":[{"id":"i1","x":0.1,"y":0.2,"width":0.3,"height":0.4,"rotation":1.5,"url":"u","createdAt":"2026-12-01T10:00:00Z","updatedAt":"2026-12-01T10:00:00Z"}],"createdAt":"2026-12-01T10:00:00Z","updatedAt":"2026-12-01T10:00:00Z"}]}]}}
  """

  func testTheSnapshotIsDecodedAsTheServerWritesIt() async throws {
    let t = RecordingTransport()
    t.answers["/api/hnotes/sync/snapshot"] = (200, Data(snapshotJSON.utf8))
    let hnotes = try await make(t).snapshot()
    XCTAssertEqual(hnotes.count, 1)
    XCTAssertTrue(hnotes[0].isPinned)
    XCTAssertTrue(hnotes[0].isInfinite)
    XCTAssertEqual(hnotes[0].pages[0].template, "grid-dark")
    XCTAssertEqual(hnotes[0].pages[0].images[0].rotation, 1.5)
    XCTAssertNil(hnotes[0].pages[0].previewUrl)
  }

  func testEveryRequestIsAGetWithTheToken() async throws {
    let t = RecordingTransport()
    t.answers["/api/hnotes/sync/snapshot"] = (200, Data(snapshotJSON.utf8))
    t.answers["/api/hnotes/h1/pages/p1/blobs/drawing"] = (200, Data([1, 2, 3]))
    let source = make(t)
    _ = try await source.snapshot()
    let drawing = try await source.data(of: .drawing(hnote: "h1", page: "p1"))
    XCTAssertEqual(drawing, Data([1, 2, 3]))
    _ = try await source.data(of: .image(hnote: "h1", page: "p1", image: "i1"))
    XCTAssertEqual(t.requests.map { $0.httpMethod }, ["GET", "GET", "GET"])
    XCTAssertTrue(t.requests.allSatisfy { $0.httpBody == nil && $0.value(forHTTPHeaderField: "Authorization") == "Bearer secret" })
    XCTAssertEqual(t.requests[2].url?.path, "/api/hnotes/h1/pages/p1/blobs/images/i1")
  }

  func testA404BlobIsNilAndA401IsUnauthorized() async throws {
    let t = RecordingTransport()
    t.answers["/api/hnotes/h/pages/p/blobs/drawing"] = (401, Data())
    let source = make(t)
    let missing = try await source.data(of: .background(hnote: "h", page: "p"))
    XCTAssertNil(missing)
    do { _ = try await source.data(of: .drawing(hnote: "h", page: "p")); XCTFail("401 must throw") } catch { XCTAssertEqual(error as? ApiFailure, .unauthorized) }
  }

  func testNoServerIsNotConfigured() async {
    let settings = SyncSettings(defaults: UserDefaults(suiteName: "import.test.\(UUID().uuidString)")!, tokens: MemoryTokenStore(), isTestRun: true, testURL: nil)
    do { _ = try await ServerHnoteSource(settings: settings, transport: RecordingTransport()).snapshot(); XCTFail() } catch { XCTAssertEqual(error as? ApiFailure, .notConfigured) }
  }
}
