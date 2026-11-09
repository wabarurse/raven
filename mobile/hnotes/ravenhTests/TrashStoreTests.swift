import XCTest
@testable import ravenh

/// The trash (raven's notes trash, for notebooks): move to trash, restore,
/// delete forever and empty trash in the repo, and how each one syncs — the
/// tombstone outbox, the manifest that leaves trashed notebooks out, and a
/// hydrate that neither resurrects nor loses a notebook.
final class TrashStoreTests: XCTestCase {
  var stack: TestStack!

  override func setUpWithError() throws {
    MockServer.reset()
    stack = try TestStack()
  }

  override func tearDown() {
    stack = nil
    MockServer.reset()
  }

  private func ok(_ data: Any) -> MockReply { .json(["data": data]) }

  private func tombstones() throws -> [String] {
    try stack.db.all("SELECT entity || ':' || id AS t FROM tombstones ORDER BY t").map { $0.string("t") }
  }

  /// A notebook with one inked page and an image (blobs on disk).
  private func inkedNotebook(_ title: String) throws -> (hnote: Hnote, page: HnotePage) {
    let repo = stack.repo
    let hnote = try repo.createHnote(title: title)
    let page = try repo.createPage(hnote.id)
    try repo.savePageDrawing(page.id, drawingTmp: stack.tempFile("d-\(title)", "ink"), previewTmp: stack.tempFile("p-\(title)", "png"))
    _ = try repo.addPageImage(page.id, source: stack.tempFile("i-\(title).png", "photo"), geometry: ImageGeometry(x: 0.1, y: 0.1, width: 0.2, height: 0.2))
    return (try XCTUnwrap(repo.getHnote(hnote.id)), page)
  }

  /// Every push the mock server sees, plus the bookmark list endpoint.
  private func recordPushes() -> () -> [[String: Any]] {
    var pushes: [[String: Any]] = []
    MockServer.handler = { request in
      if request.url.hasSuffix("/api/hnotes/sync/push") {
        pushes.append(request.json)
        return self.ok(["serverTime": "2026-11-09T00:00:00Z"])
      }
      if request.url.hasSuffix("/api/hnotes") { return self.ok([]) }
      return self.ok([String: Any]())
    }
    return { pushes }
  }

  // MARK: repo

  func testMigrationV6AddsDeletedAtAndLegacyRowsAreLive() throws {
    XCTAssertEqual(stack.userVersion, HnoteSchema.migrations.count)
    XCTAssertNotNil(try stack.db.get("SELECT name FROM pragma_table_info('hnotes') WHERE name = 'deleted_at'"))
    let legacy = try TestStack { db in
      for m in HnoteSchema.migrations.prefix(5) { try db.exec(m) }
      try db.exec("PRAGMA user_version = 5")
      try db.exec("INSERT INTO hnotes (id, title, is_pinned, created_at, updated_at, dirty) VALUES ('kept', 'Sketches', 0, '2020', '2020', 0)")
    }
    XCTAssertEqual(legacy.repairs, [])
    XCTAssertEqual(try legacy.repo.listHnotes().map(\.id), ["kept"])
    XCTAssertEqual(try legacy.repo.listTrashedHnotes(), [])
    XCTAssertEqual(try legacy.schema(), try stack.schema())
  }

  func testSelfHealsAV6DbMissingDeletedAt() throws {
    let legacy = try TestStack { db in
      for m in HnoteSchema.migrations.prefix(5) { try db.exec(m) }
      try db.exec("PRAGMA user_version = 6") // lies: v6 never ran
    }
    XCTAssertEqual(legacy.repairs, ["hnotes.deleted_at"])
    XCTAssertEqual(try legacy.schema(), try stack.schema())
  }

  func testMoveToTrashKeepsRowsAndBlobsAndLeavesTheLibrary() throws {
    let repo = stack.repo
    let (doc, page) = try inkedNotebook("Doc")
    let other = try repo.createHnote(title: "Other")
    try repo.trashHnote(doc.id)

    XCTAssertEqual(try repo.listHnotes().map(\.id), [other.id], "the library lists live notebooks only")
    let trashed = try repo.listTrashedHnotes()
    XCTAssertEqual(trashed.map(\.id), [doc.id])
    XCTAssertTrue(trashed[0].isTrashed)
    XCTAssertNotNil(trashed[0].deletedAt)
    XCTAssertNotNil(trashed[0].previewUrl, "the trash shows the cover")
    XCTAssertEqual(try repo.getHnote(doc.id)?.isTrashed, true)
    XCTAssertEqual(try repo.listPages(doc.id).map(\.id), [page.id], "pages stay for a restore")
    XCTAssertTrue(stack.exists("hnotes/\(doc.id)"), "blobs stay on the device")
    XCTAssertEqual(try tombstones(), ["hnote:\(doc.id)"])

    // Trashing twice is a no-op (the first deletion date stands).
    let first = trashed[0].deletedAt
    try repo.trashHnote(doc.id)
    XCTAssertEqual(try repo.getHnote(doc.id)?.deletedAt, first)
  }

  func testTrashListsMostRecentlyTrashedFirst() throws {
    let repo = stack.repo
    let a = try repo.createHnote(title: "A")
    let b = try repo.createHnote(title: "B")
    try repo.trashHnote(a.id)
    try stack.db.run("UPDATE hnotes SET deleted_at = '2020-01-01T00:00:00.000Z' WHERE id = ?", [a.id])
    try repo.trashHnote(b.id)
    XCTAssertEqual(try repo.listTrashedHnotes().map(\.id), [b.id, a.id])
  }

  func testRestoreBringsItBackDirtyAndDropsTheTombstone() throws {
    let repo = stack.repo
    let (doc, page) = try inkedNotebook("Doc")
    try repo.trashHnote(doc.id)
    try stack.db.run("UPDATE hnotes SET dirty = 0") // as if the trash had been pushed
    try repo.restoreHnote(doc.id)

    let back = try XCTUnwrap(repo.getHnote(doc.id))
    XCTAssertFalse(back.isTrashed)
    XCTAssertEqual(try repo.listHnotes().map(\.id), [doc.id])
    XCTAssertEqual(try repo.listTrashedHnotes(), [])
    XCTAssertEqual(try repo.listPages(doc.id).map(\.id), [page.id])
    XCTAssertEqual(try repo.listPages(doc.id).first?.images.count, 1)
    XCTAssertEqual(try tombstones(), [])
    XCTAssertEqual(try stack.db.get("SELECT dirty FROM hnotes WHERE id = ?", [doc.id])?.int("dirty"), 1)
    // Restoring a live notebook is a no-op.
    try repo.restoreHnote(doc.id)
    XCTAssertEqual(try repo.listHnotes().count, 1)
  }

  func testDeleteForeverAndEmptyTrashRemoveRowsAndBlobsButKeepTombstones() throws {
    let repo = stack.repo
    let (a, _) = try inkedNotebook("A")
    let (b, _) = try inkedNotebook("B")
    let (c, _) = try inkedNotebook("C")
    let live = try repo.createHnote(title: "Live")
    for id in [a.id, b.id, c.id] { try repo.trashHnote(id) }

    try repo.deleteHnote(a.id)
    XCTAssertNil(try repo.getHnote(a.id))
    XCTAssertFalse(stack.exists("hnotes/\(a.id)"))
    XCTAssertEqual(Set(try repo.listTrashedHnotes().map(\.id)), [b.id, c.id])

    XCTAssertEqual(Set(try repo.emptyTrash()), [b.id, c.id])
    XCTAssertEqual(try repo.listTrashedHnotes(), [])
    XCTAssertFalse(stack.exists("hnotes/\(b.id)"))
    XCTAssertFalse(stack.exists("hnotes/\(c.id)"))
    XCTAssertEqual(try repo.listHnotes().map(\.id), [live.id], "empty trash leaves the library alone")
    XCTAssertEqual(try stack.db.get("SELECT COUNT(*) AS n FROM hnote_pages")?.int("n"), 0)
    XCTAssertEqual(try tombstones(), [a.id, b.id, c.id].map { "hnote:\($0)" }.sorted(),
                   "the server copy is soft-deleted and hydrate must never bring it back")
  }

  // MARK: sync

  func testPushSoftDeletesATrashedNotebookAndLeavesItOutOfTheManifest() async throws {
    let pushes = recordPushes()
    let (doc, _) = try inkedNotebook("Doc")
    let keep = try stack.repo.createHnote(title: "Keep")
    _ = try await stack.sync.push(api)
    try stack.repo.trashHnote(doc.id)
    let pending = try await stack.sync.countPendingChanges()
    XCTAssertEqual(pending, 1, "the tombstone is what the trash owes the server")
    _ = try await stack.sync.push(api)

    let manifest = try XCTUnwrap(pushes().last)
    XCTAssertEqual((manifest["hnotes"] as? [[String: Any]])?.map { $0["id"] as? String }, [keep.id],
                   "a trashed notebook is not re-sent (the server's upsert would revive it)")
    XCTAssertEqual((manifest["pages"] as? [[String: Any]])?.count, 0)
    XCTAssertEqual((manifest["images"] as? [[String: Any]])?.count, 0)
    XCTAssertEqual((manifest["deletes"] as? [String: Any])?["hnotes"] as? [String], [doc.id])
    XCTAssertEqual(try tombstones(), [])
    XCTAssertEqual(try stack.repo.getHnote(doc.id)?.isTrashed, true, "still in the device's trash")
    let after = try await stack.sync.countPendingChanges()
    XCTAssertEqual(after, 0)
    let again = try await stack.sync.push(api)
    XCTAssertEqual(again, .nothingDirty)
  }

  func testRestoreAfterThePushReSendsTheNotebookWithItsPages() async throws {
    let pushes = recordPushes()
    let (doc, page) = try inkedNotebook("Doc")
    _ = try await stack.sync.push(api)
    try stack.repo.trashHnote(doc.id)
    _ = try await stack.sync.push(api) // server: soft-deleted
    try stack.repo.restoreHnote(doc.id)
    let pending = try await stack.sync.countPendingChanges()
    XCTAssertGreaterThan(pending, 0)
    _ = try await stack.sync.push(api)

    let manifest = try XCTUnwrap(pushes().last)
    XCTAssertEqual((manifest["hnotes"] as? [[String: Any]])?.map { $0["id"] as? String }, [doc.id],
                   "the upsert clears the server's deleted_at")
    XCTAssertEqual((manifest["pages"] as? [[String: Any]])?.map { $0["id"] as? String }, [page.id])
    XCTAssertEqual((manifest["pages"] as? [[String: Any]])?.first?["hasDrawing"] as? Bool, true)
    XCTAssertEqual((manifest["images"] as? [[String: Any]])?.count, 1)
    XCTAssertEqual((manifest["deletes"] as? [String: Any])?["hnotes"] as? [String], [])
    let after = try await stack.sync.countPendingChanges()
    XCTAssertEqual(after, 0)
  }

  func testTrashThenRestoreBeforeAnyPushNeverTellsTheServer() async throws {
    let pushes = recordPushes()
    let (doc, _) = try inkedNotebook("Doc")
    _ = try await stack.sync.push(api)
    try stack.repo.trashHnote(doc.id)
    try stack.repo.restoreHnote(doc.id)
    _ = try await stack.sync.push(api)
    let manifest = try XCTUnwrap(pushes().last)
    XCTAssertEqual((manifest["deletes"] as? [String: Any])?["hnotes"] as? [String], [])
    XCTAssertEqual((manifest["hnotes"] as? [[String: Any]])?.map { $0["id"] as? String }, [doc.id])
  }

  func testUnpushedInkOfATrashedNotebookWaitsAndGoesUpOnRestore() async throws {
    let pushes = recordPushes()
    let (doc, page) = try inkedNotebook("Doc") // never pushed
    try stack.repo.trashHnote(doc.id)
    _ = try await stack.sync.push(api)
    XCTAssertEqual(MockServer.recorded.filter { $0.method == "PUT" }.count, 0, "no blob uploads for a trashed notebook")
    XCTAssertEqual(try stack.db.get("SELECT drawing_dirty FROM hnote_pages WHERE id = ?", [page.id])?.int("drawing_dirty"), 1)

    try stack.repo.restoreHnote(doc.id)
    _ = try await stack.sync.push(api)
    let uploads = MockServer.recorded.filter { $0.method == "PUT" }.map(\.url)
    XCTAssertTrue(uploads.contains("http://api.test/api/hnotes/\(doc.id)/pages/\(page.id)/blobs/drawing"), "\(uploads)")
    XCTAssertEqual((pushes().last?["hnotes"] as? [[String: Any]])?.map { $0["id"] as? String }, [doc.id])
    let after = try await stack.sync.countPendingChanges()
    XCTAssertEqual(after, 0)
  }

  func testDeleteForeverAfterThePushReSendsTheIdempotentDelete() async throws {
    let pushes = recordPushes()
    let (doc, _) = try inkedNotebook("Doc")
    _ = try await stack.sync.push(api)
    try stack.repo.trashHnote(doc.id)
    _ = try await stack.sync.push(api)
    try stack.repo.deleteHnote(doc.id)
    _ = try await stack.sync.push(api)
    XCTAssertEqual((pushes().last?["deletes"] as? [String: Any])?["hnotes"] as? [String], [doc.id])
    XCTAssertEqual((pushes().last?["hnotes"] as? [[String: Any]])?.count, 0)
    XCTAssertNil(try stack.repo.getHnote(doc.id))
  }

  func testBookmarkEditOfATrashedNotebookWaitsForItsRestore() async throws {
    var patches: [String] = []
    MockServer.handler = { request in
      if request.method == "PATCH" { patches.append(request.url); return self.ok([String: Any]()) }
      if request.url.hasSuffix("/api/hnotes") { return self.ok([]) }
      return self.ok(["serverTime": "now"])
    }
    let doc = try stack.repo.createHnote(title: "Doc")
    _ = try await stack.sync.push(api)
    try stack.repo.updateHnote(doc.id, isPinned: true)
    try stack.repo.trashHnote(doc.id)
    _ = try await stack.sync.push(api)
    XCTAssertEqual(patches, [], "the server would 404 a PATCH on its soft-deleted row")
    try stack.repo.restoreHnote(doc.id)
    _ = try await stack.sync.push(api)
    XCTAssertEqual(patches, ["http://api.test/api/hnotes/\(doc.id)"])
    let after = try await stack.sync.countPendingChanges()
    XCTAssertEqual(after, 0)
  }

  // MARK: hydrate

  private func snapshot(_ ids: [String]) -> [String: Any] {
    [
      "serverTime": "now",
      "hnotes": ids.map { id -> [String: Any] in
        ["id": id, "title": "Server \(id)", "isPinned": false, "createdAt": "2020", "updatedAt": "2020",
         "pages": [["id": "p-\(id)", "position": 0, "drawingUrl": "http://s.test/\(id)/d", "createdAt": "2020", "updatedAt": "2020"]]]
      },
    ]
  }

  /// A first hydrate that runs after the user has trashed / deleted forever a
  /// notebook the server still has live (the push had not gone up yet):
  /// trashed stays in the trash with its own content, deleted-forever stays
  /// gone, and the live ones arrive.
  func testHydrateNeverResurrectsTrashedOrDeletedForeverNotebooks() async throws {
    let repo = stack.repo
    // This device already has "trashed" (its own copy, with local ink) and had "purged".
    try stack.db.exec("INSERT INTO hnotes (id, title, is_pinned, created_at, updated_at, dirty) VALUES ('trashed', 'Mine', 0, '2020', '2020', 0)")
    let page = try repo.createPage("trashed")
    try repo.savePageDrawing(page.id, drawingTmp: stack.tempFile("d", "local ink"), previewTmp: stack.tempFile("p", "png"))
    try stack.db.exec("INSERT INTO hnotes (id, title, is_pinned, created_at, updated_at, dirty) VALUES ('purged', 'Gone', 0, '2020', '2020', 0)")
    try repo.trashHnote("trashed")
    try repo.trashHnote("purged")
    try repo.deleteHnote("purged")

    MockServer.handler = { request in
      if request.url.hasSuffix("/api/hnotes/sync/snapshot") { return self.ok(self.snapshot(["trashed", "purged", "live"])) }
      return .text("server bytes")
    }
    let hydrated = try await stack.sync.hydrate(api)
    XCTAssertTrue(hydrated)

    XCTAssertEqual(try repo.listHnotes().map(\.id), ["live"], "only the live server notebook joins the library")
    XCTAssertEqual(try repo.listTrashedHnotes().map(\.id), ["trashed"], "the trashed one stays in the trash")
    XCTAssertEqual(try repo.getHnote("trashed")?.title, "Mine", "local state wins over the server copy")
    XCTAssertEqual(try repo.listPages("trashed").map(\.id), [page.id])
    XCTAssertEqual(stack.contents(ofUrl: try repo.listPages("trashed").first?.drawingUrl), "local ink")
    XCTAssertNil(try repo.getHnote("purged"), "deleted forever stays deleted")
    XCTAssertFalse(stack.exists("hnotes/purged"))
    XCTAssertEqual(try tombstones(), ["hnote:purged", "hnote:trashed"], "both deletions still go up")
  }

  /// The other direction: hydrate must not lose a trashed notebook either —
  /// the server no longer lists it (snapshot = live only), and the device keeps
  /// it in the trash, restorable.
  func testHydrateKeepsATrashedNotebookTheServerNoLongerLists() async throws {
    let (doc, page) = try inkedNotebook("Doc")
    try stack.repo.trashHnote(doc.id)
    MockServer.handler = { request in
      if request.url.hasSuffix("/api/hnotes/sync/snapshot") { return self.ok(self.snapshot([])) }
      return .text("bytes")
    }
    let hydrated = try await stack.sync.hydrate(api)
    XCTAssertTrue(hydrated)
    XCTAssertEqual(try stack.repo.listTrashedHnotes().map(\.id), [doc.id])
    try stack.repo.restoreHnote(doc.id)
    XCTAssertEqual(try stack.repo.listHnotes().map(\.id), [doc.id])
    XCTAssertEqual(stack.contents(ofUrl: try stack.repo.listPages(doc.id).first { $0.id == page.id }?.drawingUrl), "ink")
  }
}
