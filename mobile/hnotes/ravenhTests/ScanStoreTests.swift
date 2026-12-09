import UIKit
import XCTest
@testable import ravenh

/// The scanned-pages pool: add, newest-first order (a session's pages stay in
/// page order), the stored JPEG (capped, ~0.85), delete removing the file with
/// the entry, the index surviving a relaunch and healing after a crash, and
/// nothing of it in hnotes.db.
@MainActor
final class ScanStoreTests: XCTestCase {
  private var root: URL!
  private var clock = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-scans-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let dir = root!
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
  }

  /// A store whose clock moves one minute per call, so sessions are ordered.
  private func makeStore() -> ScanStore {
    ScanStore(root: root, now: { [unowned self] in
      clock = clock.addingTimeInterval(60)
      return clock
    })
  }

  private func page(_ width: CGFloat = 400, _ height: CGFloat = 500, _ color: UIColor = .systemTeal) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
      color.setFill()
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
  }

  func testAddStoresEveryPageAsAJpegUnderScans() async throws {
    let store = makeStore()
    let added = try await store.add([page(), page(300, 300)])
    XCTAssertEqual(added.count, 2)
    XCTAssertEqual(store.items.map(\.id), added.map(\.id))
    for item in added {
      let file = store.url(for: item)
      XCTAssertEqual(file.deletingLastPathComponent().lastPathComponent, "scans")
      XCTAssertEqual(file.pathExtension, "jpg")
      let bytes = try Data(contentsOf: file)
      XCTAssertEqual(Array(bytes.prefix(2)), [0xFF, 0xD8], "a JPEG")
    }
    XCTAssertEqual(added[0].width, 400)
    XCTAssertEqual(added[0].height, 500)
    XCTAssertEqual(added[1].width, 300)
  }

  func testNewestSessionFirstAndPagesOfASessionInOrder() async throws {
    let store = makeStore()
    let first = try await store.add([page(), page()])
    let second = try await store.add([page()])
    let third = try await store.add([page(), page(), page()])
    XCTAssertEqual(store.items.map(\.id), third.map(\.id) + second.map(\.id) + first.map(\.id))
    XCTAssertEqual(third.map(\.page), [0, 1, 2])
  }

  func testLongestSideIsCappedAndSmallScansAreNotUpscaled() async throws {
    let store = makeStore()
    let big = try await store.add([page(4400, 2200)])
    XCTAssertEqual(big[0].width, Int(ScanStore.maxSide))
    XCTAssertEqual(big[0].height, Int(ScanStore.maxSide) / 2)
    let stored = try XCTUnwrap(UIImage(contentsOfFile: store.url(for: big[0]).path))
    XCTAssertEqual(stored.size.width, ScanStore.maxSide)
    let small = try await store.add([page(600, 800)])
    XCTAssertEqual(small[0].width, 600)
    XCTAssertEqual(small[0].height, 800)
  }

  func testDeleteRemovesTheEntryAndItsFile() async throws {
    let store = makeStore()
    let added = try await store.add([page(), page()])
    let doomed = added[0]
    try store.delete(doomed.id)
    XCTAssertEqual(store.items.map(\.id), [added[1].id])
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(for: doomed).path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: store.url(for: added[1]).path))
    // Deleting what is gone is fine.
    XCTAssertNoThrow(try store.delete(doomed.id))
    XCTAssertEqual(store.items.count, 1)
  }

  func testIndexSurvivesRelaunch() async throws {
    let store = makeStore()
    let first = try await store.add([page(), page()])
    let second = try await store.add([page()])
    try store.delete(first[1].id)
    let relaunched = makeStore()
    XCTAssertEqual(relaunched.items, store.items)
    XCTAssertEqual(relaunched.items.map(\.id), [second[0].id, first[0].id])
    XCTAssertTrue(FileManager.default.fileExists(atPath: relaunched.url(for: first[0]).path))
  }

  func testRelaunchHealsAfterACrash() async throws {
    let store = makeStore()
    let added = try await store.add([page(), page()])
    // A crash between writing an image and the index: an unlisted file…
    let stray = store.directory.appendingPathComponent("stray.jpg")
    try Data([0xFF, 0xD8]).write(to: stray)
    // …and an index entry whose file was lost.
    try FileManager.default.removeItem(at: store.url(for: added[0]))
    let relaunched = makeStore()
    XCTAssertEqual(relaunched.items.map(\.id), [added[1].id])
    XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path))
    XCTAssertEqual(makeStore().items.map(\.id), [added[1].id], "the healed index was written back")
  }

  func testAnUnreadableIndexKeepsEveryImage() async throws {
    let store = makeStore()
    let added = try await store.add([page(400, 500), page(300, 300)])
    try Data("{ not json".utf8).write(to: store.directory.appendingPathComponent("index.json"))
    let relaunched = makeStore()
    for item in added { XCTAssertTrue(FileManager.default.fileExists(atPath: relaunched.url(for: item).path), "no scan is deleted") }
    XCTAssertEqual(Set(relaunched.items.map(\.id)), Set(added.map(\.id)), "the pool is rebuilt from its images")
    XCTAssertEqual(relaunched.item(added[0].id)?.width, 400)
    XCTAssertEqual(relaunched.item(added[0].id)?.height, 500)
  }

  func testAFailedAddLeavesNothingBehind() async throws {
    let store = makeStore()
    do {
      _ = try await store.add([page(), UIImage()])
      XCTFail("an empty image cannot be stored")
    } catch {}
    XCTAssertTrue(store.items.isEmpty)
    let files = (try? FileManager.default.contentsOfDirectory(atPath: store.directory.path)) ?? []
    XCTAssertTrue(files.filter { $0.hasSuffix(".jpg") }.isEmpty)
  }

  func testThePoolIsNotInTheSyncedDatabase() async throws {
    let stack = try TestStack()
    let store = ScanStore(root: stack.root)
    _ = try await store.add([page()])
    let tables = try stack.db.all("SELECT name FROM sqlite_master WHERE type = 'table'").map { $0.string("name") }
    XCTAssertFalse(tables.contains { $0.contains("scan") })
    XCTAssertTrue(FileManager.default.fileExists(atPath: stack.root.appendingPathComponent("scans/index.json").path))
  }
}

/// `ScansModel`: scan → stored, cancel → nothing, no camera → a notice.
@MainActor
final class ScansModelTests: XCTestCase {
  private final class ScriptedSource: ScanSource {
    var isSupported = true
    var pages: [UIImage] = []
    var failure: Error?
    private(set) var opened = 0
    func scan() async throws -> [UIImage] {
      opened += 1
      if let failure { throw failure }
      return pages
    }
  }

  private func makeModel(_ source: ScanSource) -> ScansModel {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-scansmodel-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return ScansModel(store: ScanStore(root: root), source: source)
  }

  func testScanNewStoresTheScannedPages() async {
    let source = ScriptedSource()
    source.pages = [GeneratedScanSource.page(session: 1, number: 1), GeneratedScanSource.page(session: 1, number: 2)]
    let model = makeModel(source)
    let added = await model.scanNew()
    XCTAssertEqual(added.count, 2)
    XCTAssertEqual(model.items.map(\.id), added.map(\.id))
    XCTAssertNil(model.notice)
    XCTAssertFalse(model.busy)
  }

  func testACancelledScanAddsNothing() async {
    let source = ScriptedSource()
    let model = makeModel(source)
    let added = await model.scanNew()
    XCTAssertTrue(added.isEmpty)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertNil(model.notice)
  }

  func testWithoutACameraTheScannerNeverOpensAndTheNoticeSaysSo() async {
    let source = ScriptedSource()
    source.isSupported = false
    let model = makeModel(source)
    let added = await model.scanNew()
    XCTAssertTrue(added.isEmpty)
    XCTAssertEqual(source.opened, 0)
    XCTAssertEqual(model.notice, ScansModel.unsupportedNotice)
  }

  func testAFailedScanSetsANotice() async {
    let source = ScriptedSource()
    source.failure = ScanError(message: "boom")
    let model = makeModel(source)
    _ = await model.scanNew()
    XCTAssertEqual(model.notice, "scan failed — boom")
    XCTAssertTrue(model.items.isEmpty)
  }

  func testDeleteRemovesAScan() async {
    let source = ScriptedSource()
    source.pages = [GeneratedScanSource.page(session: 1, number: 1)]
    let model = makeModel(source)
    let added = await model.scanNew()
    model.delete(added[0])
    XCTAssertTrue(model.items.isEmpty)
  }

  func testTheGeneratedSourceReturnsNumberedPagesAndHonoursUnsupported() async throws {
    let source = GeneratedScanSource()
    let first = try await source.scan()
    XCTAssertEqual(first.count, 2)
    XCTAssertEqual(first[0].size, CGSize(width: 850, height: 1100))
    let none = GeneratedScanSource(supported: false)
    XCTAssertFalse(none.isSupported)
    do {
      _ = try await none.scan()
      XCTFail("an unsupported source throws")
    } catch {}
  }
}
