import XCTest
import InkCore
import InkRender
@testable import InkLibrary

final class ScanStoreTests: XCTestCase {
  var root: URL!
  var clock: TestClock!

  override func setUpWithError() throws {
    root = temporaryDirectory("scans")
    clock = TestClock()
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

  func store() -> ScanStore { ScanStore(root: root, now: clock.now) }

  func page(_ seed: UInt8, width: Int = 850, height: Int = 1100) -> ScannedPage {
    // Any bytes will do for the store; a real JPEG where the header is read.
    ScannedPage(jpeg: Data([0xFF, 0xD8, seed, 0xFF, 0xD9]), width: width, height: height)
  }

  func testASessionIsKeptNewestFirstAndInPageOrder() throws {
    let s = store()
    let first = try s.add([page(1), page(2)])
    clock.tick()
    let second = try s.add([page(3)])
    XCTAssertEqual(first.map { $0.page }, [0, 1])
    XCTAssertEqual(s.items.map { $0.id }, second.map { $0.id } + first.map { $0.id }, "the newest session first, inside it page order")
    XCTAssertEqual(try s.data(for: first[1]), page(2).jpeg)
    XCTAssertEqual(first[0].aspect, 850.0 / 1100, accuracy: 1e-9)
    XCTAssertTrue(try s.add([]).isEmpty)
  }

  func testTheIndexSurvivesARelaunchAndDeleteRemovesTheFile() throws {
    let s = store()
    let items = try s.add([page(1), page(2)])
    let again = store()
    XCTAssertEqual(again.items, s.items)
    try again.delete(items[0].id)
    XCTAssertFalse(FileManager.default.fileExists(atPath: again.url(for: items[0]).path))
    XCTAssertEqual(store().items.map { $0.id }, [items[1].id])
    try again.delete(UUID())   // unknown: nothing
  }

  func testAnUnlistedFileIsRemovedAndAMissingOneDropped() throws {
    let s = store()
    let items = try s.add([page(1), page(2)])
    try Data([1]).write(to: s.directory.appendingPathComponent(UUID().uuidString.lowercased() + ".jpg"))
    try FileManager.default.removeItem(at: s.url(for: items[0]))
    let again = store()
    XCTAssertEqual(again.items.map { $0.id }, [items[1].id])
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: again.directory.path).filter { $0.hasSuffix(".jpg") }.count, 1)
  }

  func testAnUnreadableIndexIsRebuiltFromTheImagesNeverReadAsNoScans() throws {
    let s = store()
    let jpeg = try ScanImageEncoder.encode(try makeImage(120, 90)).jpeg
    let item = try s.add([ScannedPage(jpeg: jpeg, width: 1, height: 1)])[0]
    try Data("{ nope".utf8).write(to: s.directory.appendingPathComponent("index.json"))
    let again = store()
    XCTAssertEqual(again.items.count, 1, "the scan is still there")
    XCTAssertEqual(again.items[0].id, item.id)
    XCTAssertEqual(again.items[0].width, 120, "its size came from the JPEG's header")
    XCTAssertEqual(again.items[0].height, 90)
  }

  func testObserversAreToldOfChanges() throws {
    final class Spy: ScanStoreObserver { var count = 0; func scanStoreDidChange(_ store: ScanStore) { count += 1 } }
    let s = store()
    let spy = Spy()
    s.observers.add(spy)
    let items = try s.add([page(1)])
    try s.delete(items[0].id)
    XCTAssertEqual(spy.count, 2)
  }

  func makeImage(_ w: Int, _ h: Int) throws -> CGImage {
    let c = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    c.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    return try XCTUnwrap(c.makeImage())
  }

  // MARK: A scanned page syncs as any PDF page does

  func testAScannedPageSyncsWithItsNotebookAsAContentNamedAsset() async throws {
    let server = FakeInkServer()
    let a = try Device(server: server), b = try Device(server: server)
    let (record, asset, pdf) = try makeScanNotebook(on: a)
    let sent = try await a.sync()
    XCTAssertEqual(sent.pushed, 1)
    XCTAssertEqual(server.puts.filter { $0.contains("/blobs/asset/") }.count, 1, "the PDF goes up once, named by its hash")
    XCTAssertEqual(a.library.record(record.id)?.hasPDF, true)

    let got = try await b.sync()
    XCTAssertEqual(got.pulled, 1)
    let read = try NotebookStorage.readAll(at: b.library.packageURL(record.id))
    XCTAssertEqual(read.pages.count, 2)
    XCTAssertEqual(read.pages[1].background.pdfPage?.asset, asset)
    XCTAssertEqual(try DirectoryAssetStore(notebook: b.library.packageURL(record.id)).data(for: asset), pdf, "the same bytes arrived")
  }
}
