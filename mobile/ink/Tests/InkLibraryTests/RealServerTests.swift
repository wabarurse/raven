import XCTest
import InkCore
@testable import InkLibrary

/// Two devices against the REAL Go server (backend/cmd/api on a throwaway Postgres + MinIO): `npm run test:ravenink:sync` starts the stack and sets
/// RAVEN_REAL_API (a loopback URL) and RAVEN_REAL_API_TOKEN. Without them these tests are skipped, so `swift test` never needs a server and never
/// reaches one that is not the run's own.
final class RealServerTests: XCTestCase {
  var url: String!
  var token: String!

  override func setUpWithError() throws {
    let env = ProcessInfo.processInfo.environment
    guard let url = env["RAVEN_REAL_API"], let token = env["RAVEN_REAL_API_TOKEN"] else { throw XCTSkip("RAVEN_REAL_API is not set") }
    guard let host = URL(string: url)?.host, host == "127.0.0.1" || host == "localhost" else { throw XCTSkip("the real-server run is for a loopback server only") }
    self.url = url
    self.token = token
  }

  func device(clock: TestClock = TestClock(), token: String? = nil) throws -> Device {
    try Device(server: URLSessionTransport(), address: url, clock: clock, token: token ?? self.token)
  }

  func testTwoDevicesRoundTripThroughTheRealServer() async throws {
    let clock = TestClock()
    clock.time = Date()
    let a = try device(clock: clock), b = try device(clock: clock)

    // A makes a notebook with ink and sends it; B receives it, bytes and all.
    let made = try a.library.create(title: "Real server", template: .gridDark)
    try writeStroke(into: a.library.packageURL(made.id))
    clock.tick()
    a.library.noteSaved(made.id, summary: NotebookSummary(pages: try NotebookStorage.readAll(at: a.library.packageURL(made.id)).pages))
    let sent = try await a.sync()
    XCTAssertEqual(sent.pushed, 1)
    let got = try await b.sync()
    XCTAssertGreaterThanOrEqual(got.pulled, 1, "(the server is shared by the tests of this run: other notebooks may arrive too)")
    XCTAssertEqual(b.library.record(made.id)?.title, "Real server")
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(made.id)), 1)

    // A rename travels; a later edit on B wins over an earlier one on A, which is kept as a copy on A.
    clock.tick()
    a.library.rename(made.id, to: "A first")
    clock.tick(30)
    b.library.rename(made.id, to: "B later")
    _ = try await a.sync()
    let b2 = try await b.sync()
    XCTAssertEqual(b2.notices.map { $0.kind }, [.keptThisDevice])
    let a2 = try await a.sync()
    XCTAssertEqual(a.library.record(made.id)?.title, "B later")
    XCTAssertGreaterThanOrEqual(a2.pulled, 1)

    // Delete on B reaches A.
    clock.tick(30)
    b.library.delete(made.id)
    _ = try await b.sync()
    let a3 = try await a.sync()
    XCTAssertGreaterThanOrEqual(a3.removed, 1)
    XCTAssertNil(a.library.record(made.id))
  }

  func testTheServerRefusesAWrongToken() async throws {
    let wrong = try device(token: "not-the-token")
    _ = try wrong.library.create(template: .gridDark)
    do { _ = try await wrong.sync(); XCTFail("must be refused") } catch { XCTAssertEqual(error as? ApiFailure, .unauthorized) }
  }

  func testALargeAssetAndAPDFSizedBlobGoUp() async throws {
    let a = try device(), b = try device()
    let made = try a.library.create(title: "Assets", template: .gridDark)
    // An asset is a file named by its hash: a few MB of bytes.
    let bytes = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    let assets = DirectoryAssetStore(notebook: a.library.packageURL(made.id))
    _ = try FileManager.default.createDirectory(at: a.library.packageURL(made.id).appendingPathComponent("assets"), withIntermediateDirectories: true)
    let id = try assets.put(bytes)
    a.clock.tick()
    a.library.noteSaved(made.id, summary: NotebookSummary(pageCount: 1, coverTone: .dark, hasPDF: false))
    _ = try await a.sync()
    _ = try await b.sync()
    let copy = DirectoryAssetStore(notebook: b.library.packageURL(made.id))
    XCTAssertEqual(try copy.data(for: id), bytes)
  }
}
