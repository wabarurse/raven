import XCTest
import simd
@testable import InkCore

/// An image on a page: its frame in page units, the similarity that moves it, the store that holds a page's images and the edits that
/// undo inverts.
final class ImageModelTests: XCTestCase {
  func asset(_ n: UInt8) -> AssetID { AssetID(bytes: [UInt8](repeating: n, count: 32))! }

  func image(_ id: UInt64, x: Double = 100, y: Double = 100, width: Double = 80, angle: Double = 0, pw: Int = 400, ph: Int = 200, asset n: UInt8 = 1) -> ImageItem {
    ImageItem(id: ImageID(id), asset: asset(n), pixelWidth: pw, pixelHeight: ph, center: Vec2(x, y), width: width, angle: angle)
  }

  func assertNear(_ a: Vec2, _ b: Vec2, accuracy: Double = 1e-9, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.x, b.x, accuracy: accuracy, message, file: file, line: line)
    XCTAssertEqual(a.y, b.y, accuracy: accuracy, message, file: file, line: line)
  }

  // MARK: Frame

  func testCornersBoundsAndAspect() {
    let item = image(1)
    XCTAssertEqual(item.height, 40, "400 x 200 pixels at 80 units wide: aspect kept")
    XCTAssertEqual(item.corners, [Vec2(60, 80), Vec2(140, 80), Vec2(140, 120), Vec2(60, 120)])
    XCTAssertEqual(item.bounds, Rect(x: 60, y: 80, width: 80, height: 40))
  }

  func testTurnedAQuarterTheBoundsSwapTheirSides() {
    let item = image(1, angle: .pi / 2)
    assertNear(item.corners[0], Vec2(120, 60), accuracy: 1e-9, "the top-left corner went round clockwise")
    XCTAssertEqual(item.bounds.width, 40, accuracy: 1e-9)
    XCTAssertEqual(item.bounds.height, 80, accuracy: 1e-9)
    XCTAssertTrue(item.contains(Vec2(100, 65)), "inside the turned picture")
    XCTAssertFalse(item.contains(Vec2(125, 100)), "outside it (it would be inside the unturned one)")
  }

  func testContainsHonoursTheSlack() {
    let item = image(1)
    XCTAssertTrue(item.contains(Vec2(141, 100), slack: 2))
    XCTAssertFalse(item.contains(Vec2(145, 100), slack: 2))
  }

  func testASimilarityMovesTheItemLikeItMovesItsCorners() {
    let item = image(1, angle: 0.4)
    let t = Similarity2D.about(Vec2(30, 40), scale: 1.7, angle: 0.6).then(.translation(Vec2(5, -9)))
    let moved = item.transformed(by: t)
    XCTAssertEqual(moved.id, item.id)
    XCTAssertEqual(moved.asset, item.asset)
    XCTAssertEqual(moved.width, item.width * 1.7, accuracy: 1e-9)
    XCTAssertEqual(moved.angle, 1.0, accuracy: 1e-9)
    for (a, b) in zip(moved.corners, item.corners.map(t.apply)) { assertNear(a, b, accuracy: 1e-9, "every corner is where the similarity puts it") }
    XCTAssertEqual(moved.aspect, item.aspect, "never stretched")
  }

  func testAssetIdentityRoundTripsThroughHex() throws {
    let id = AssetHash.id(of: Data("a picture".utf8))
    XCTAssertEqual(id.hex.count, 64)
    XCTAssertEqual(AssetID(hex: id.hex), id)
    XCTAssertNil(AssetID(hex: "xyz"))
    XCTAssertEqual(AssetHash.id(of: Data("a picture".utf8)), id, "the same bytes, the same name")
    XCTAssertNotEqual(AssetHash.id(of: Data("another".utf8)), id)
  }

  // MARK: Edits and the store

  func testAnEditsInverseRestoresTheExactListAndPlaces() throws {
    let list = [image(1), image(2), image(3), image(4)]
    let edit = ImageEdit(changes: [
      .init(index: 1, removed: [list[1]], inserted: []),
      .init(index: 4, removed: [], inserted: [image(5)]),
    ])
    let after = try XCTUnwrap(edit.applied(to: list))
    XCTAssertEqual(after.map { $0.id.raw }, [1, 3, 4, 5])
    XCTAssertEqual(try XCTUnwrap(edit.inverse.applied(to: after)), list)
    XCTAssertEqual(edit.inverse.inverse, edit)
    XCTAssertNil(edit.applied(to: [image(9)]), "an edit that does not fit changes nothing")
  }

  func testTouchingChangesMerge() {
    let list = [image(1), image(2), image(3)]
    let edit = ImageEdit.removing([ImageID(1), ImageID(2)], from: list)
    XCTAssertEqual(edit.changes.count, 1)
    XCTAssertEqual(edit.removedCount, 2)
  }

  func testTheStoreKeepsZOrderAnnouncesEditsAndFindsImagesById() {
    var next: UInt64 = 0
    let store = ImageStore(makeID: { next += 1; return next })
    let page = PageID()
    final class Watcher: ImageStoreObserver {
      var changes: [ImageChange] = []
      func imageStore(_ store: ImageStore, page: PageID, didChange change: ImageChange) { changes.append(change) }
    }
    let watcher = Watcher()
    store.observers.add(watcher)
    let a = image(store.makeImageID().raw), b = image(store.makeImageID().raw)
    store.append([a], to: page)
    store.append([b], to: page)
    XCTAssertEqual(store.images(on: page).map { $0.id }, [a.id, b.id], "newest on top")
    XCTAssertEqual(store.image(b.id, on: page), b)
    let edit = store.remove([a.id], from: page)
    XCTAssertEqual(store.images(on: page).map { $0.id }, [b.id])
    XCTAssertTrue(store.apply(try! XCTUnwrap(edit).inverse, on: page))
    XCTAssertEqual(store.images(on: page).map { $0.id }, [a.id, b.id], "back at the bottom, where it was")
    XCTAssertEqual(watcher.changes, [.edited(removed: 0, inserted: 1), .edited(removed: 0, inserted: 1), .edited(removed: 1, inserted: 0), .edited(removed: 0, inserted: 1)])
    XCTAssertEqual(store.revision(of: page), 4)
    XCTAssertEqual(store.totalCount, 2)
  }

  func testNewIdsAreNeverZeroAndNotInUse() {
    var sequence: [UInt64] = [0, 7, 7, 8]
    let store = ImageStore(makeID: { sequence.removeFirst() })
    let page = PageID()
    let first = store.makeImageID()
    XCTAssertEqual(first.raw, 7, "zero is skipped")
    store.append([image(first.raw)], to: page)
    XCTAssertEqual(store.makeImageID().raw, 8, "7 is taken")
  }

  // MARK: Lazy loading

  final class FakeSource: PageImageSource {
    var pages: [PageID: [ImageItem]] = [:]
    var failing: Set<PageID> = []
    var reads = 0
    func hasImages(on page: PageID) -> Bool { !(pages[page] ?? []).isEmpty }
    func readImages(for page: PageID) throws -> [ImageItem] {
      reads += 1
      if failing.contains(page) { throw NotebookArchive.Failure.truncated }
      return pages[page] ?? []
    }
  }

  func testAPageIsReadOnceWhenFirstTouchedAndANewestImageGoesOnTopOfIt() {
    let store = ImageStore()
    let source = FakeSource()
    let page = PageID(), other = PageID()
    source.pages[page] = [image(1), image(2)]
    store.attach(source: source)
    XCTAssertEqual(store.count(on: page), 0, "nothing is read until it is asked for")
    store.append([image(3)], to: page)
    XCTAssertEqual(store.images(on: page).map { $0.id.raw }, [1, 2, 3])
    store.ensureLoaded(page)
    XCTAssertEqual(source.reads, 1)
    store.ensureLoaded(other)
    XCTAssertEqual(source.reads, 1, "a page the source has nothing for is not read")
  }

  func testAnUnreadablePageShowsNoImagesAndIsListed() {
    let store = ImageStore()
    let source = FakeSource()
    let page = PageID()
    source.pages[page] = [image(1)]
    source.failing = [page]
    store.attach(source: source)
    store.ensureLoaded(page)
    XCTAssertEqual(store.count(on: page), 0)
    XCTAssertEqual(store.unreadablePages, [page])
  }

  func testPrefetchReadsOffTheMainThreadAndAppliesOnTheQueueGiven() {
    let applied = DispatchQueue(label: "test.apply")
    let store = ImageStore(applyQueue: applied)
    let source = FakeSource()
    let page = PageID()
    source.pages[page] = [image(1)]
    store.attach(source: source)
    store.prefetch([page])
    let done = expectation(description: "applied")
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { applied.async { done.fulfill() } }
    wait(for: [done], timeout: 5)
    XCTAssertEqual(applied.sync { store.count(on: page) }, 1)
  }

  // MARK: Placement of a new image

  func testANewImageFitsSixtyPercentOfThePageAndNeverStretches() {
    let page = Vec2(595, 842)
    XCTAssertEqual(ImagePlacement.width(pixelWidth: 4032, pixelHeight: 3024, pageSize: page), 357, accuracy: 1e-9, "60 % of the width")
    XCTAssertEqual(ImagePlacement.width(pixelWidth: 1000, pixelHeight: 6000, pageSize: page), 505.2 / 6, accuracy: 1e-9, "a tall one is limited by 60 % of the height")
    XCTAssertEqual(ImagePlacement.width(pixelWidth: 200, pixelHeight: 100, pageSize: page), 200, "a small one keeps its pixels as units")
    XCTAssertEqual(ImagePlacement.width(pixelWidth: 20, pixelHeight: 10, pageSize: page), 96, accuracy: 1e-9, "a tiny one is made big enough to grab")
    let clip = ImagePlacement.clip(asset: asset(1), pixelWidth: 4032, pixelHeight: 3024, pageSize: page)
    XCTAssertEqual(clip.images[0].height, 357 * 0.75, accuracy: 1e-9)
  }
}
