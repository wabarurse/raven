import XCTest
import InkCore
@testable import InkLibrary

/// "Move to another notebook": the pages, their ink, pictures (crop included), PDF backgrounds and the assets under them land in the other notebook's
/// package, which becomes a local change for the sync; undo takes them out again.
final class NotebookPageDestinationTests: XCTestCase {
  var clock: TestClock!
  var root: URL!
  var library: NotebookLibrary!

  override func setUpWithError() throws {
    clock = TestClock()
    root = temporaryDirectory()
    library = try NotebookLibrary(root: root, now: clock.now)
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

  struct Kit {
    var bundles: [PageBundle]
    var assets: MemoryAssetStore
    var photo: AssetID
    var pdf: AssetID
    var crop: CropRect
  }

  /// Two pages: a PDF page with one stroke, and a ruled page with a cropped picture and two strokes of one group.
  func kit() throws -> Kit {
    let assets = MemoryAssetStore()
    let photo = try assets.put(Data("a photo".utf8))
    let pdf = try assets.put(Data("a pdf".utf8))
    let crop = CropRect(x0: 0.1, y0: 0.2, x1: 0.6, y1: 0.8)
    func stroke(_ id: UInt64, group: UInt64? = nil) -> Stroke {
      Stroke(id: StrokeID(id), color: InkColor(hex: 0x203040), nodes: StrokeChain.line(from: StrokeNode(Vec2(10, 20), radius: 1), to: StrokeNode(Vec2(80, 60), radius: 2)), group: group.map { StrokeID($0) })
    }
    let first = PageBundle(page: Page(size: Vec2(300, 400), background: .pdf(PDFPageRef(asset: pdf, index: 2))), strokes: [stroke(7)])
    let image = ImageItem(id: ImageID(11), asset: photo, pixelWidth: 400, pixelHeight: 300, center: Vec2(100, 100), width: 90, angle: 0.3, crop: crop)
    let second = PageBundle(page: Page(background: .template(.gridDark)), strokes: [stroke(8), stroke(9, group: 8)], images: [image])
    return Kit(bundles: [first, second], assets: assets, photo: photo, pdf: pdf, crop: crop)
  }

  func testPagesLandAtTheEndWithInkPicturesCropAndAssets() throws {
    let target = try library.create(title: "Target", template: .gridDark)
    try writeStroke(into: library.packageURL(target.id))
    let kit = try kit()
    let destination = NotebookPageDestination(library: library, target: .existing(target.id))
    XCTAssertEqual(destination.title, "Target")
    try destination.receive(kit.bundles, assets: kit.assets)

    let read = try NotebookStorage.readAll(at: library.packageURL(target.id))
    XCTAssertEqual(read.pages.count, 3, "after the notebook's own page")
    XCTAssertEqual(read.pages.dropFirst().map { $0.id }, kit.bundles.map { $0.page.id })
    XCTAssertEqual(read.pages[1].background.pdfPage, PDFPageRef(asset: kit.pdf, index: 2), "the PDF page")
    XCTAssertEqual(read.pages[1].size, Vec2(300, 400))
    XCTAssertEqual(read.images[kit.bundles[1].page.id]?.first?.crop, kit.crop, "the crop is kept")
    XCTAssertEqual(read.images[kit.bundles[1].page.id]?.first?.asset, kit.photo)
    XCTAssertEqual(read.strokes[kit.bundles[1].page.id]?.count, 2)
    let ids = read.strokes.values.flatMap { $0 }.map { $0.id }
    XCTAssertEqual(Set(ids).count, ids.count, "stroke ids are unique in the notebook")
    let pieces = try XCTUnwrap(read.strokes[kit.bundles[1].page.id])
    XCTAssertEqual(pieces[1].group, pieces[0].id, "pieces of one stroke still share a group")

    let assets = DirectoryAssetStore(notebook: library.packageURL(target.id))
    XCTAssertEqual(try assets.data(for: kit.photo), Data("a photo".utf8), "the picture's bytes were copied")
    XCTAssertEqual(try assets.data(for: kit.pdf), Data("a pdf".utf8), "and the PDF's")
    let record = try XCTUnwrap(library.record(target.id))
    XCTAssertEqual(record.pageCount, 3)
    XCTAssertTrue(record.hasPDF)
  }

  func testTheTargetBecomesALocalChangeForTheSync() throws {
    let target = try library.create(title: "Target", template: .gridDark)
    library.update(target.id) { $0.sync.dirty = false; $0.sync.serverRevision = 4 }
    clock.tick(60)
    try NotebookPageDestination(library: library, target: .existing(target.id)).receive(try kit().bundles, assets: try kit().assets)
    let record = try XCTUnwrap(library.record(target.id))
    XCTAssertTrue(record.sync.dirty, "the sync will push it")
    XCTAssertEqual(record.editedAt, clock.time)
    XCTAssertTrue(record.hasPDF, "a PDF page is in it now (the PDFs section)")
  }

  func testReceivingTwiceDoesNotDoublePagesAndDiscardTakesThemOut() throws {
    let target = try library.create(title: "Target", template: .gridDark)
    let kit = try kit()
    let destination = NotebookPageDestination(library: library, target: .existing(target.id))
    try destination.receive(kit.bundles, assets: kit.assets)
    try destination.receive(kit.bundles, assets: kit.assets)
    XCTAssertEqual(try NotebookStorage.readAll(at: library.packageURL(target.id)).pages.count, 3, "a redo replaces, it does not double")
    try destination.discard(pageIDs: kit.bundles.map { $0.page.id })
    let read = try NotebookStorage.readAll(at: library.packageURL(target.id))
    XCTAssertEqual(read.pages.count, 1, "the undo leaves the notebook as it was")
    XCTAssertTrue(read.images.isEmpty)
    XCTAssertEqual(library.record(target.id)?.pageCount, 1)
    let files = try FileManager.default.contentsOfDirectory(atPath: library.packageURL(target.id).appendingPathComponent("pages").path)
    XCTAssertEqual(files.count, 0, "the pages' files went with them")
    XCTAssertTrue(library.record(target.id)?.sync.dirty ?? false)
  }

  func testANewNotebookHoldsExactlyTheMovedPagesAndUndoDeletesIt() throws {
    let kit = try kit()
    let before = library.records.count
    let destination = NotebookPageDestination(library: library, target: .newNotebook(title: "Moved pages", template: .gridDark))
    try destination.receive(kit.bundles, assets: kit.assets)
    let id = try XCTUnwrap(destination.notebookID)
    XCTAssertEqual(library.records.count, before + 1)
    let read = try NotebookStorage.readAll(at: library.packageURL(id))
    XCTAssertEqual(read.pages.map { $0.id }, kit.bundles.map { $0.page.id }, "no blank page of its own")
    XCTAssertEqual(read.images[kit.bundles[1].page.id]?.first?.crop, kit.crop)
    XCTAssertEqual(library.record(id)?.title, "Moved pages")
    XCTAssertEqual(library.record(id)?.hasPDF, true)
    try destination.discard(pageIDs: kit.bundles.map { $0.page.id })
    XCTAssertEqual(library.records.count, before, "an undone move leaves no notebook behind")
    XCTAssertFalse(FileManager.default.fileExists(atPath: library.packageURL(id).path))
    try destination.receive(kit.bundles, assets: kit.assets)
    XCTAssertEqual(library.records.count, before + 1, "and a redo makes it again")
  }

  func testAMissingNotebookRefusesTheMove() throws {
    let target = try library.create(title: "Gone", template: .gridDark)
    let destination = NotebookPageDestination(library: library, target: .existing(target.id))
    library.purge(target.id)
    XCTAssertThrowsError(try destination.receive(try kit().bundles, assets: try kit().assets))
  }
}
