import UIKit
import XCTest
@testable import ravenh

/// Importing scanned pages into a notebook: N scans → N new pages right after
/// the current one, each with a background file (the same repo path as a PDF
/// page, so they are dirty for the next push), the pool untouched; an infinite
/// notebook gets the scans as images on its one canvas instead.
@MainActor
final class ScanImportTests: XCTestCase {
  private var app: AppModel!
  private var model: NotebookModel!
  private var defaults: UserDefaults!
  private let suite = "ravenh.scanimport.tests"

  override func setUp() async throws {
    defaults = UserDefaults(suiteName: suite)
    defaults.removePersistentDomain(forName: suite)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-scanimport-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    app = try AppModel(root: root, session: MockServer.session, scanner: GeneratedScanSource())
  }

  override func tearDown() async throws {
    model?.leave()
    defaults.removePersistentDomain(forName: suite)
  }

  private func open(_ hnoteId: String) {
    model = NotebookModel(
      hnoteId: hnoteId, app: app, colors: ColorPresetStore(defaults: defaults),
      penWidths: WidthPresetStore(kind: .pen, defaults: defaults), prefs: InkPreferences(defaults: defaults))
  }

  private func path(_ url: String?) -> String? { HnotePdf.rawFileUrl(url)?.path }

  func testImportAddsOnePageAfterTheCurrentOneForEachScan() async throws {
    let hnote = try app.repo.createHnote(layout: .pages)
    let existing = [try app.repo.createPage(hnote.id), try app.repo.createPage(hnote.id), try app.repo.createPage(hnote.id)]
    open(hnote.id)
    let before = model.pages.map(\.id)
    XCTAssertEqual(before.count, 3, "the repo's pages; the model adds none")
    XCTAssertEqual(before, existing.map(\.id))
    model.jump(to: 1)

    // Two scans in the pool; import in the order chosen (second scan first).
    let scans = await app.scans.scanNew()
    XCTAssertEqual(scans.count, 2)
    let poolBefore = app.scans.items
    await model.importScans([scans[1].id, scans[0].id])

    XCTAssertNil(model.toast)
    let after = model.pages
    XCTAssertEqual(after.count, 5)
    XCTAssertEqual(Array(after[0...1]).map(\.id), Array(before[0...1]), "pages up to the current one stay")
    XCTAssertEqual(after[4].id, before[2], "pages behind move down")
    XCTAssertEqual(after.map(\.position), [0, 1, 2, 3, 4])
    for page in [after[2], after[3]] {
      let file = try XCTUnwrap(path(page.backgroundUrl), "a scanned page has a background")
      XCTAssertTrue(file.hasSuffix("/pages/\(page.id)/background.png"), "under the Blobs key a PDF page uses")
      XCTAssertTrue(FileManager.default.fileExists(atPath: file))
      let row = try app.db.get("SELECT dirty, background_dirty FROM hnote_pages WHERE id = ?", [page.id])
      XCTAssertEqual(row?.int("dirty"), 1)
      XCTAssertEqual(row?.int("background_dirty"), 1, "queued for the next push like a PDF page")
    }
    XCTAssertNil(after[1].backgroundUrl)
    XCTAssertNotEqual(after[2].id, after[3].id)
    XCTAssertEqual(model.activePageIndex, 2, "the first new page is current")

    // The backgrounds are real images (PNG), the second scan first.
    let first = try XCTUnwrap(UIImage(contentsOfFile: try XCTUnwrap(path(after[2].backgroundUrl))))
    XCTAssertEqual(first.size, CGSize(width: 850, height: 1100))
    let png = try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(path(after[2].backgroundUrl))))
    XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47])

    // The pool is as it was, files included.
    XCTAssertEqual(app.scans.items, poolBefore)
    for item in poolBefore { XCTAssertTrue(FileManager.default.fileExists(atPath: app.scans.store.url(for: item).path)) }
  }

  func testImportingTheSameScanTwiceMakesTwoIndependentPages() async throws {
    let hnote = try app.repo.createHnote(layout: .pages)
    _ = try app.repo.createPage(hnote.id)
    open(hnote.id)
    let scans = await app.scans.scanNew()
    await model.importScans([scans[0].id])
    await model.importScans([scans[0].id])
    XCTAssertEqual(model.pages.count, 3)
    XCTAssertEqual(Set(model.pages.compactMap { path($0.backgroundUrl) }).count, 2)
    XCTAssertEqual(app.scans.items.count, 2)
  }

  func testDeletingAScanLeavesTheImportedPageIntact() async throws {
    let hnote = try app.repo.createHnote(layout: .pages)
    _ = try app.repo.createPage(hnote.id)
    open(hnote.id)
    let scans = await app.scans.scanNew()
    await model.importScans([scans[0].id])
    app.scans.delete(scans[0])
    let page = try XCTUnwrap(model.pages.last)
    XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(path(page.backgroundUrl))))
  }

  func testUnknownScansImportNothing() async throws {
    let hnote = try app.repo.createHnote(layout: .pages)
    _ = try app.repo.createPage(hnote.id)
    open(hnote.id)
    await model.importScans(["no-such-scan"])
    XCTAssertEqual(model.pages.count, 1)
  }

  func testAnInfiniteNotebookPlacesScansOnItsCanvasAsImages() async throws {
    let hnote = try app.repo.createHnote(layout: .infinite)
    open(hnote.id)
    let scans = await app.scans.scanNew()
    await model.importScans(scans.map(\.id))
    XCTAssertNil(model.toast)
    XCTAssertEqual(model.pages.count, 1, "an infinite notebook never gains pages")
    XCTAssertEqual(model.pages[0].images.count, 2)
    XCTAssertNil(model.pages[0].backgroundUrl)
    XCTAssertEqual(app.scans.items.count, 2)
  }
}
