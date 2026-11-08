import XCTest
@testable import ravenh

/// The hnotes.db store against real SQLite in a temp directory: the same
/// migrations, repo SQL and blob layout the Capacitor app's store.test.ts
/// covers, so both stores stay interchangeable on the server.
final class StoreTests: XCTestCase {
  var stack: TestStack!

  override func setUpWithError() throws {
    MockServer.reset()
    stack = try TestStack()
  }

  override func tearDown() { stack = nil }

  private func seedHnote(_ db: SQLiteDatabase) throws {
    try db.exec("INSERT INTO hnotes (id, title, is_pinned, created_at, updated_at, dirty) VALUES ('kept', 'Sketches', 1, '2020', '2020', 0)")
  }

  // MARK: migrations

  func testMigrationsReachV5AndAreIdempotent() throws {
    XCTAssertEqual(stack.userVersion, 5)
    XCTAssertEqual(stack.repairs, [])
    XCTAssertEqual(try HnoteSchema.migrate(stack.db), [])
    XCTAssertEqual(stack.userVersion, 5)
    XCTAssertNotNil(try stack.db.get("SELECT name FROM pragma_table_info('hnote_pages') WHERE name = 'template'"))
    XCTAssertEqual(try stack.db.get("SELECT dflt_value FROM pragma_table_info('hnotes') WHERE name = 'layout'")?.string("dflt_value"), "'pages'")
    XCTAssertEqual(try stack.db.get("PRAGMA journal_mode")?.string("journal_mode"), "wal")
  }

  func testV3DbMigratesToV5WithRowsIntact() throws {
    let legacy = try TestStack { db in
      for m in HnoteSchema.migrations.prefix(3) { try db.exec(m) }
      try db.exec("PRAGMA user_version = 3")
      try self.seedHnote(db)
    }
    XCTAssertEqual(legacy.userVersion, 5)
    XCTAssertEqual(legacy.repairs, [])
    let rows = try legacy.db.all("SELECT id, title, is_pinned, dirty, layout FROM hnotes")
    XCTAssertEqual(rows.count, 1)
    XCTAssertEqual(rows[0].string("title"), "Sketches")
    XCTAssertEqual(rows[0].int("is_pinned"), 1)
    XCTAssertEqual(rows[0].int("dirty"), 0)
    XCTAssertEqual(rows[0].string("layout"), "pages")
    XCTAssertNotNil(try legacy.db.get("SELECT name FROM sqlite_master WHERE name = 'hnote_bookmarks'"))
    XCTAssertEqual(try legacy.schema(), try stack.schema()) // same shape as a fresh install
  }

  /// The #82 self-heal: a db whose user_version says 4 but whose v4 was the
  /// bookmarks table (the feat/hnotes-core-polish build) is missing the layout
  /// column. The repair pass restores the shape without touching rows.
  func testSelfHealsMisshapenV4DbWithoutLosingRows() throws {
    let legacy = try TestStack { db in
      for m in HnoteSchema.migrations.prefix(3) { try db.exec(m) }
      try db.exec("CREATE TABLE hnote_bookmarks (hnote_id TEXT PRIMARY KEY REFERENCES hnotes(id) ON DELETE CASCADE, value INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1)")
      try db.exec("PRAGMA user_version = 4")
      try self.seedHnote(db)
      try db.exec("INSERT INTO hnote_bookmarks (hnote_id, value, revision) VALUES ('kept', 3, 2)")
    }
    XCTAssertEqual(legacy.userVersion, 5)
    XCTAssertEqual(legacy.repairs, ["hnotes.layout"])
    XCTAssertEqual(try legacy.db.get("SELECT dflt_value FROM pragma_table_info('hnotes') WHERE name = 'layout'")?.string("dflt_value"), "'pages'")
    let kept = try legacy.db.all("SELECT id, title, is_pinned, dirty, layout FROM hnotes")
    XCTAssertEqual(kept.map { [$0.string("id"), $0.string("title"), $0.string("layout")] }, [["kept", "Sketches", "pages"]])
    let bookmarks = try legacy.db.all("SELECT * FROM hnote_bookmarks")
    XCTAssertEqual(bookmarks.map { [$0.string("hnote_id"), "\($0.int("value"))", "\($0.int("revision"))"] }, [["kept", "3", "2"]])
    // The failing insert from the bug report now works, and a repeat open is a no-op.
    let created = try legacy.repo.createHnote(title: "Endless", layout: .infinite)
    XCTAssertEqual(try legacy.repo.getHnote(created.id)?.layout, HnoteLayout.infinite)
    let before = try legacy.schema()
    XCTAssertEqual(try HnoteSchema.migrate(legacy.db), [])
    XCTAssertEqual(try legacy.schema(), before)
    XCTAssertEqual(try legacy.db.get("SELECT count(*) AS n FROM hnotes")?.int("n"), 2)
  }

  /// The other #82 shape: layout present, bookmarks table missing.
  func testSelfHealsMissingBookmarksTable() throws {
    let legacy = try TestStack { db in
      for m in HnoteSchema.migrations.prefix(4) { try db.exec(m) }
      try db.exec("PRAGMA user_version = 5") // lies: v5 never ran
      try self.seedHnote(db)
    }
    XCTAssertEqual(legacy.repairs, ["hnote_bookmarks"])
    XCTAssertEqual(try legacy.schema(), try stack.schema())
    XCTAssertNoThrow(try legacy.repo.updateHnote("kept", isPinned: false))
    XCTAssertEqual(try legacy.db.get("SELECT count(*) AS n FROM hnote_bookmarks")?.int("n"), 1)
  }

  func testFailedMigrationStepLeavesDbAtLastAppliedVersionAndRethrows() throws {
    // v3 ran but the layout step cannot apply: the column already exists under a different shape.
    XCTAssertThrowsError(try TestStack { db in
      for m in HnoteSchema.migrations.prefix(3) { try db.exec(m) }
      try db.exec("PRAGMA user_version = 3")
      try db.exec("ALTER TABLE hnotes ADD COLUMN layout BLOB")
    }) { error in
      XCTAssertTrue("\(error)".contains("duplicate column"), "\(error)")
    }
    // Re-open the same file shape by hand to inspect where it stopped.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-mig-\(UUID().uuidString).db")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try SQLiteDatabase(url: dir)
    for m in HnoteSchema.migrations.prefix(3) { try db.exec(m) }
    try db.exec("PRAGMA user_version = 3")
    try db.exec("ALTER TABLE hnotes ADD COLUMN layout BLOB")
    XCTAssertThrowsError(try HnoteSchema.migrate(db))
    XCTAssertEqual(db.userVersion, 3)
    XCTAssertNil(try db.get("SELECT name FROM sqlite_master WHERE name = 'hnote_bookmarks'"))
  }

  // MARK: notebooks

  func testLayoutIsChosenAtCreationAndNeverFlips() throws {
    let paged = try stack.repo.createHnote(title: "Paged")
    let infinite = try stack.repo.createHnote(title: "Endless", layout: .infinite)
    XCTAssertEqual(paged.layout, .pages)
    XCTAssertEqual(infinite.layout, .infinite)
    try stack.repo.updateHnote(infinite.id, title: .some("Still endless"))
    XCTAssertEqual(try stack.repo.getHnote(infinite.id)?.layout, HnoteLayout.infinite)
    XCTAssertThrowsError(try stack.db.exec("UPDATE hnotes SET layout = 'spiral' WHERE id = '\(paged.id)'")) { error in
      XCTAssertTrue("\(error)".contains("CHECK"), "\(error)")
    }
  }

  func testNumberedDefaultTitlesAndPinnedFirst() throws {
    XCTAssertEqual(try stack.repo.createHnote().title, "new hnote (1)")
    XCTAssertEqual(try stack.repo.createHnote(title: "  ").title, "new hnote (2)")
    let named = try stack.repo.createHnote(title: "Sketches")
    XCTAssertEqual(try stack.repo.updateHnote(named.id, isPinned: true)?.title, "Sketches")
    XCTAssertEqual(try stack.repo.updateHnote(named.id, title: .some(nil))?.title, "new hnote (3)")
    XCTAssertEqual(try stack.repo.listHnotes().first?.id, named.id) // pinned first
  }

  func testBackfillsUnnamedHnotesWithoutCollisions() throws {
    try stack.db.exec("INSERT INTO hnotes (id, title, created_at, updated_at) VALUES ('named', 'Sketches', '2020', '2020'), ('reserved', 'new hnote (1)', '2020', '2020'), ('blank', '  ', '2021', '2021'), ('null', NULL, '2022', '2022')")
    let titles = { try self.stack.db.all("SELECT title FROM hnotes ORDER BY created_at, id").map { $0.string("title") } }
    try stack.db.exec(HnoteSchema.backfillTitlesSql())
    XCTAssertEqual(try titles(), ["Sketches", "new hnote (1)", "new hnote (2)", "new hnote (3)"])
    try stack.db.exec(HnoteSchema.backfillTitlesSql())
    XCTAssertEqual(try titles(), ["Sketches", "new hnote (1)", "new hnote (2)", "new hnote (3)"])
  }

  // MARK: pages

  func testPagesInsertReorderSaveDrawingsCoverAndTombstones() throws {
    let repo = stack.repo
    let hnote = try repo.createHnote(title: "Doc")
    let first = try repo.createPage(hnote.id, template: "grid")
    let second = try repo.createPage(hnote.id)
    let inserted = try repo.createPage(hnote.id, atPosition: 0)
    XCTAssertEqual(try repo.listPages(hnote.id).map { $0.id }, [inserted.id, first.id, second.id])
    XCTAssertEqual(first.template, "grid")

    let drawing = try stack.tempFile("d.bin", "ink"), preview = try stack.tempFile("p.png", "png")
    try repo.savePageDrawing(inserted.id, drawingTmp: drawing, previewTmp: preview)
    XCTAssertFalse(FileManager.default.fileExists(atPath: drawing.path)) // moved, not copied
    let saved = try repo.listPages(hnote.id)[0]
    XCTAssertEqual(stack.contents(ofUrl: saved.drawingUrl), "ink")
    XCTAssertTrue(saved.previewUrl?.contains("preview.png?v=") == true, saved.previewUrl ?? "nil")
    XCTAssertTrue(try repo.getHnote(hnote.id)?.previewUrl?.contains("\(inserted.id)/preview.png") == true)

    try repo.reorderPage(second.id, to: 0)
    XCTAssertEqual(try repo.listPages(hnote.id).map { $0.id }, [second.id, inserted.id, first.id])
    XCTAssertNil(try repo.getHnote(hnote.id)?.previewUrl) // page 0 has no preview now

    try repo.deletePage(inserted.id)
    XCTAssertEqual(try repo.listPages(hnote.id).map { [$0.id, "\($0.position)"] }, [[second.id, "0"], [first.id, "1"]])
    XCTAssertFalse(stack.exists("hnotes/\(hnote.id)/pages/\(inserted.id)"))
    let tombstone = try stack.db.get("SELECT entity, hnote_id FROM tombstones WHERE id = ?", [inserted.id])
    XCTAssertEqual(tombstone?.string("entity"), "page")
    XCTAssertEqual(tombstone?.string("hnote_id"), hnote.id)
  }

  /// The home card's cover: page 1's preview (versioned by the hnote's
  /// updated_at, so a re-rendered page 1 is a new URL) on page 1's template.
  func testCoverFollowsFirstPagePreviewAndTemplate() throws {
    let repo = stack.repo
    let hnote = try repo.createHnote(title: "Cover")
    XCTAssertNil(try repo.getHnote(hnote.id)?.coverTemplate, "no pages, no cover template")
    let first = try repo.createPage(hnote.id, template: "grid-dark")
    let second = try repo.createPage(hnote.id, template: "lined")
    XCTAssertEqual(try repo.getHnote(hnote.id)?.coverTemplate, "grid-dark")
    XCTAssertEqual(try repo.listHnotes().first { $0.id == hnote.id }?.coverTemplate, "grid-dark")
    XCTAssertNil(try repo.getHnote(hnote.id)?.previewUrl, "no preview until page 1 is saved")

    try repo.savePageDrawing(first.id, drawingTmp: stack.tempFile("d1", "ink"), previewTmp: stack.tempFile("p1", "png"))
    let v1 = try XCTUnwrap(repo.getHnote(hnote.id)?.previewUrl)
    Thread.sleep(forTimeInterval: 0.01) // a later updated_at
    try repo.savePageDrawing(first.id, drawingTmp: stack.tempFile("d2", "ink2"), previewTmp: stack.tempFile("p2", "png2"))
    let v2 = try XCTUnwrap(repo.getHnote(hnote.id)?.previewUrl)
    XCTAssertNotEqual(v1, v2, "page 1 re-rendered → a new cover URL (the thumbnail cache reloads)")

    try repo.reorderPage(second.id, to: 0)
    XCTAssertEqual(try repo.getHnote(hnote.id)?.coverTemplate, "lined", "the cover follows the new page 1")
  }

  func testPageImagesKeepGeometryAndBlobs() throws {
    let repo = stack.repo
    let a = try repo.createHnote(title: "A")
    let page = try repo.createPage(a.id)
    try repo.savePageDrawing(page.id, drawingTmp: stack.tempFile("d", "ink"), previewTmp: stack.tempFile("p", "png"))
    let image = try XCTUnwrap(repo.addPageImage(page.id, source: stack.tempFile("photo.png", "photo"), geometry: ImageGeometry(x: 0.1, y: 0.2, width: 0.4, height: 0.3)))
    XCTAssertEqual(stack.contents(ofUrl: image.url), "photo")
    try repo.updatePageImage(image.id, geometry: ImageGeometry(x: 0.1, y: 0.2, width: 0.4, height: 0.3, rotation: 1.5))
    let saved = try XCTUnwrap(repo.listPages(a.id).first)
    XCTAssertEqual(saved.images.count, 1)
    XCTAssertEqual(saved.images.first?.rotation, 1.5)
    XCTAssertEqual(stack.contents(ofUrl: saved.drawingUrl), "ink")

    try repo.deletePageImage(image.id)
    XCTAssertEqual(try repo.listPages(a.id)[0].images, [])
    try repo.deleteHnote(a.id)
    XCTAssertFalse(stack.exists("hnotes/\(a.id)"))
    XCTAssertEqual(try stack.db.get("SELECT COUNT(*) AS n FROM tombstones WHERE hnote_id = ?", [a.id])?.int("n"), 0)
    XCTAssertEqual(try stack.db.get("SELECT entity FROM tombstones WHERE id = ?", [a.id])?.string("entity"), "hnote")
  }

  func testDeletedMediaCanBeRestoredByUndo() throws {
    let repo = stack.repo
    let hnote = try repo.createHnote(title: "Media")
    let page = try repo.createPage(hnote.id)
    let image = try XCTUnwrap(repo.addPageImage(page.id, source: stack.tempFile("image.png", "pixels"), geometry: ImageGeometry(x: 0.1, y: 0.2, width: 0.3, height: 0.4)))
    try repo.deletePageImage(image.id)
    try repo.restorePageImages(page.id, images: [HnoteImageRecord(id: image.id, url: image.url, x: image.x, y: image.y, width: image.width, height: image.height, rotation: 0)])
    let restored = try XCTUnwrap(repo.listPages(hnote.id)[0].images.first)
    XCTAssertEqual(restored.id, image.id)
    XCTAssertEqual(restored.x, image.x)
    XCTAssertEqual(restored.height, image.height)
    XCTAssertEqual(stack.contents(ofUrl: restored.url), "pixels")
    XCTAssertNil(try stack.db.get("SELECT * FROM tombstones WHERE id = ?", [image.id]))
    XCTAssertEqual(try stack.db.get("SELECT image_dirty FROM hnote_page_images WHERE id = ?", [image.id])?.int("image_dirty"), 1)
  }

  func testFailedTransactionRollsBack() throws {
    struct Boom: Error {}
    XCTAssertThrowsError(try stack.db.transaction {
      try stack.db.run("INSERT INTO sync_state (key, value) VALUES ('a', '1')")
      throw Boom()
    })
    XCTAssertNil(try stack.db.get("SELECT value FROM sync_state WHERE key = 'a'"))
  }

  func testPdfImportAppendsBackgroundPages() throws {
    let repo = stack.repo
    let hnote = try repo.createHnote(title: "Scan")
    _ = try repo.createPage(hnote.id)
    let pages = try repo.importPdf(hnote.id, pageImages: [stack.tempFile("1.png", "p1"), stack.tempFile("2.png", "p2")])
    XCTAssertEqual(pages.count, 2)
    let all = try repo.listPages(hnote.id)
    XCTAssertEqual(all.map { $0.position }, [0, 1, 2])
    XCTAssertEqual(stack.contents(ofUrl: all[1].backgroundUrl), "p1")
    XCTAssertEqual(stack.contents(ofUrl: all[2].backgroundUrl), "p2")
    XCTAssertEqual(try stack.db.get("SELECT background_dirty FROM hnote_pages WHERE id = ?", [all[2].id])?.int("background_dirty"), 1)
  }
}
