import XCTest
import Metal
import InkCore
import InkRender
@testable import InkLibrary

/// Page pictures against the REAL Go server (`npm run test:ravenink:sync` sets RAVEN_REAL_API; without it the test is skipped): two devices, a page changed, the
/// picture of the old version superseded, and the pictures read back the way an agent reads them, over the server's /mcp.
final class RealPictureTests: XCTestCase {
  struct RealPageRenderer: PageRendering {
    let renderer: PagePictureRenderer
    func renderPicture(notebook package: URL, page: PageID) async -> Data? { renderer.picture(notebook: package, pageID: page)?.png }
  }

  var url: String!

  override func setUpWithError() throws {
    guard let url = ProcessInfo.processInfo.environment["RAVEN_REAL_API"] else { throw XCTSkip("RAVEN_REAL_API is not set") }
    guard let host = URL(string: url)?.host, host == "127.0.0.1" || host == "localhost" else { throw XCTSkip("the real-server run is for a loopback server only") }
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device on this machine") }
    self.url = url
  }

  /// One device with pictures on: its real renderer, everything allowed, the real API.
  func device(_ clock: TestClock) throws -> (device: Device, pictures: PictureSyncService, api: InkApi) {
    let device = try Device(server: URLSessionTransport(), address: url, clock: clock)
    let api = InkApi(settings: device.settings)
    let pictureClock = PictureClock()
    let service = PictureSyncService(
      library: device.library, server: api, renderer: RealPageRenderer(renderer: PagePictureRenderer(renderer: try PagePreviewRenderer())), conditions: FakeConditions(), state: MemoryPictureState(),
      syncRunner: nil, now: pictureClock.now, pacing: .standard, sleeper: pictureClock.sleeper)
    addTeardownBlock { service.stop() }
    return (device, service, api)
  }

  /// `tools/call` on the server's /mcp, the way an MCP client sends it; the result's content blocks.
  func mcp(_ tool: String, _ arguments: [String: Any]) async throws -> [[String: Any]] {
    var request = URLRequest(url: URL(string: url + "/mcp")!)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments]])
    let (data, response) = try await URLSession.shared.data(for: request)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let result = try XCTUnwrap(body["result"] as? [String: Any], "\(body)")
    XCTAssertEqual(result["isError"] as? Bool, false, "\(result)")
    return try XCTUnwrap(result["content"] as? [[String: Any]])
  }

  func text(_ blocks: [[String: Any]]) -> String { blocks.compactMap { $0["text"] as? String }.joined(separator: "\n") }

  func testTwoDevicesAPageChangesAndThePictureIsSupersededAndReadBackOverMcp() async throws {
    let clock = TestClock()
    clock.time = Date()
    let a = try device(clock), b = try device(clock)
    let made = try makeInkNotebook(on: a.device, title: "Pictures \(UUID().uuidString.prefix(6))", pages: 2)
    let id = made.id.uuidString.lowercased()

    // Device A pushes; the pictures follow the push.
    let sent = try await a.device.sync()
    XCTAssertEqual(sent.pushedNotebooks, [made.id])
    let listedAfterPush = try await a.api.previews(of: id)
    XCTAssertEqual(listedAfterPush.count, 0, "nothing goes before the push has told the pictures")
    let overview = text(try await mcp("read_notebook", ["id": id]))
    XCTAssertTrue(overview.contains("2 missing"), overview)

    a.pictures.syncDidFinish(sent)
    await a.pictures.idle()
    let first = try await a.api.previews(of: id)
    XCTAssertEqual(first.count, 2)
    let row = try await b.api.pull(since: 0).notebooks.first { $0.id == id }
    XCTAssertEqual(Set(first.map { "\($0.pageId)/\($0.hash)" }), Set(try XCTUnwrap(row).pages.map { "\($0.id)/\($0.hash)" }), "each picture is named by the hash the notebook's row lists")
    let currentOverview = text(try await mcp("read_notebook", ["id": id]))
    XCTAssertTrue(currentOverview.contains("2 current"), currentOverview)

    // Read back over /mcp: the image block is the PNG the device drew.
    let blocks = try await mcp("read_pages", ["id": id, "pages": [1, 2]])
    let images = blocks.filter { $0["type"] as? String == "image" }
    XCTAssertEqual(images.count, 2)
    let pulled = try await b.api.pull(since: 0).notebooks.first { $0.id == id }
    let firstPage = try XCTUnwrap(pulled?.pages.first)
    let stored = try await a.api.get(.preview(firstPage.id, hash: firstPage.hash), of: id)
    XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(images[0]["data"] as? String)), stored)
    XCTAssertEqual(PNGEncoderSize.of(stored)?.width, 1200)
    XCTAssertTrue(text(blocks).contains("picture matches the page's current ink"))

    // Device B receives the notebook, changes page 1 and pushes. Until its picture arrives the reader has the old one and says so.
    _ = try await b.device.sync()
    XCTAssertEqual(b.device.library.record(made.id)?.title, made.title)
    clock.tick(60)
    try writeMore(on: b.device, made.id, page: 0, seed: 5)
    clock.tick(60)
    let second = try await b.device.sync()
    XCTAssertEqual(second.pushedNotebooks, [made.id])
    let olderOverview = text(try await mcp("read_notebook", ["id": id]))
    XCTAssertTrue(olderOverview.contains("1 older than the page's ink"), olderOverview)

    b.pictures.syncDidFinish(second)
    await b.pictures.idle()
    let current = try await b.api.pull(since: 0).notebooks.first { $0.id == id }
    let currentNames = Set(try XCTUnwrap(current).pages.map { "\($0.id)/\($0.hash)" })
    let after = try await b.api.previews(of: id)
    XCTAssertTrue(currentNames.isSubset(of: Set(after.map { "\($0.pageId)/\($0.hash)" })), "every page has the picture of its current file")
    let overviewAfter = text(try await mcp("read_notebook", ["id": id]))
    XCTAssertTrue(overviewAfter.contains("2 current"), overviewAfter)
    XCTAssertNotEqual(first.first { $0.pageId == firstPage.id }?.hash, currentNames.first { $0.hasPrefix(firstPage.id) }?.split(separator: "/").last.map(String.init))

    // The superseded picture is dropped by the server's clean-up after the notebook's next push (it runs in the background, after a push only).
    clock.tick(60)
    b.device.library.rename(made.id, to: (made.title) + " b")
    _ = try await b.device.sync()
    var left = after
    for _ in 0..<50 where left.count != 2 {
      try await Task.sleep(nanoseconds: 100_000_000)
      left = try await b.api.previews(of: id)
    }
    XCTAssertEqual(Set(left.map { "\($0.pageId)/\($0.hash)" }), currentNames, "the old version's picture is gone, the unchanged page keeps its own")

    // Device A pulls the change; the ask's hook finds nothing left to do.
    _ = try await a.device.sync()
    let ready = await a.pictures.ensureOnServer(made.id, within: 20)
    XCTAssertEqual(ready, .ready)
  }
}

/// A PNG's size from its header.
enum PNGEncoderSize {
  static func of(_ data: Data) -> (width: Int, height: Int)? {
    guard data.count > 24, data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { return nil }
    func u32(_ at: Int) -> Int { data[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
    return (u32(16), u32(20))
  }
}
