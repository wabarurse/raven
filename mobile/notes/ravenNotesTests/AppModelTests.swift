import XCTest
@testable import ravenNotes

/// The app's state object over a temp store with a scripted server, and the
/// list's ordering. Inside the unit-test host the app model never starts a
/// sync on its own, so these drive the engine directly where one is needed.
@MainActor
final class AppModelTests: XCTestCase {
  private var root: URL!
  private var server: ScriptedServer!

  override func setUp() {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("raven-app-\(UUID().uuidString)")
    server = ScriptedServer()
    UserDefaults.standard.removeObject(forKey: AppConfig.serverUrlKey)
    UserDefaults.standard.removeObject(forKey: AppConfig.sortKey)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
    UserDefaults.standard.removeObject(forKey: AppConfig.serverUrlKey)
    UserDefaults.standard.removeObject(forKey: AppConfig.sortKey)
  }

  private func model() throws -> AppModel {
    let model = try AppModel(root: root, api: server, blobs: server)
    server.db = model.db
    return model
  }

  func testADebugBuildNeverDefaultsToProduction() {
    XCTAssertEqual(AppConfig.defaultServerUrl, "http://localhost:8080")
    XCTAssertNotEqual(AppConfig.defaultServerUrl, AppConfig.productionServerUrl)
    XCTAssertTrue(AppConfig.isUnitTestHost)
  }

  func testServerAddressesAreNormalized() {
    XCTAssertEqual(AppConfig.normalizedServerUrl(" https://example.com/// "), "https://example.com")
    XCTAssertEqual(AppConfig.normalizedServerUrl("http://localhost:8080"), "http://localhost:8080")
    XCTAssertNil(AppConfig.normalizedServerUrl("example.com"))
    XCTAssertNil(AppConfig.normalizedServerUrl("ftp://example.com"))
    XCTAssertNil(AppConfig.normalizedServerUrl(""))
  }

  func testNotesAreWrittenLocallyAndShowAtOnce() throws {
    let app = try model()
    XCTAssertTrue(app.loaded)
    XCTAssertEqual(app.notes, [])

    let first = try XCTUnwrap(app.createNote())
    let second = try XCTUnwrap(app.createNote())
    XCTAssertEqual([first.title, second.title], ["new note (1)", "new note (2)"])
    XCTAssertEqual(first.id, first.id.lowercased(), "ids are lowercase like crypto.randomUUID()")
    XCTAssertEqual(app.notes.count, 2)

    app.setBookmarked(first.id, true)
    XCTAssertEqual(app.note(first.id)?.isBookmarked, true)

    app.moveToTrash(second.id)
    XCTAssertEqual(app.notes.map(\.id), [first.id])
    XCTAssertEqual(app.trashed.map(\.id), [second.id])

    app.restore(second.id)
    XCTAssertEqual(app.notes.count, 2)
    XCTAssertEqual(app.trashed, [])

    app.moveToTrash(second.id)
    app.deleteForever(second.id)
    XCTAssertEqual(app.trashed, [])
    XCTAssertEqual(app.engine.countPending(), 1, "only the surviving note is queued")
    XCTAssertEqual(server.requests.count, 0, "nothing reaches the server from the unit-test host")
  }

  func testASyncPushesLocalNotesAndShowsPulledOnes() async throws {
    let app = try model()
    let mine = try XCTUnwrap(app.createNote())
    server.script(replies: [
      ["data": ["applied": ["notes": 1, "files": 0], "notes": "$echo"]],
      ["data": ["cursor": "5", "files": [] as [Any], "notes": [
        ["id": "remote-1", "title": "From the server", "content": "hello", "isPinned": false, "isPublic": true, "isDeleted": false,
         "createdAt": "2026-11-01T08:00:00Z", "updatedAt": "2026-11-20T08:00:00Z"],
      ]]],
    ])
    await app.engine.syncNow()
    app.reload()
    XCTAssertEqual(Set(app.notes.map(\.id)), [mine.id, "remote-1"])
    XCTAssertEqual(app.note("remote-1")?.isPublic, true)
    XCTAssertEqual(app.engine.countPending(), 0)
    XCTAssertEqual(server.requests.map { $0["url"] as? String }, ["\(TestStack.base)/api/sync/push", "\(TestStack.base)/api/sync/pull?cursor=0"])
    XCTAssertEqual(app.engine.status.snapshot.status, .idle)
    XCTAssertNotNil(app.engine.status.snapshot.lastSyncedAt)
  }

  func testChangingTheServerDropsThePullCursor() throws {
    let app = try model()
    try NotesSchema.setSyncState(app.db, SyncEngine.cursorKey, "99")
    XCTAssertFalse(app.setServerUrl("not a url"))
    XCTAssertEqual(try NotesSchema.syncState(app.db, SyncEngine.cursorKey), "99")
    XCTAssertTrue(app.setServerUrl("https://notes.example.com/"))
    XCTAssertEqual(app.serverUrlSetting, "https://notes.example.com")
    XCTAssertEqual(app.serverUrl, "https://notes.example.com")
    XCTAssertNil(try NotesSchema.syncState(app.db, SyncEngine.cursorKey))
    XCTAssertEqual(UserDefaults.standard.string(forKey: AppConfig.serverUrlKey), "https://notes.example.com")
  }

  // MARK: The list's order (NotesList.svelte `sorted`)

  private func note(_ id: String, _ title: String, created: String, updated: String, bookmarked: Bool = false) -> Note {
    Note(row: Row(values: ["id": id, "title": title, "content": "", "is_pinned": Int64(bookmarked ? 1 : 0), "is_public": Int64(0), "created_at": created, "updated_at": updated]))
  }

  func testRowsOrderLikeTheSharedExplorer() {
    let notes = [
      note("a", "banana", created: "2026-01-03T00:00:00.000Z", updated: "2026-02-01T00:00:00.000Z"),
      note("b", "Apple", created: "2026-01-02T00:00:00.000Z", updated: "2026-03-01T00:00:00.000Z"),
      note("c", "cherry", created: "2026-01-01T00:00:00.000Z", updated: "2026-01-15T00:00:00.123456Z", bookmarked: true),
      note("d", "apple", created: "2026-01-04T00:00:00.000Z", updated: "2026-03-01T00:00:00.000Z"),
    ]
    func ids(_ section: ListSection, _ sort: NoteSort) -> [String] { NotesListModel.rows(notes, section: section, sort: sort).map(\.id) }
    XCTAssertEqual(ids(.files, .updated), ["c", "b", "d", "a"], "bookmarked first, then newest edit; equal stamps keep the store's order")
    XCTAssertEqual(ids(.files, .created), ["c", "d", "a", "b"])
    XCTAssertEqual(ids(.files, .title), ["c", "d", "b", "a"], "titles compare like localeCompare: apple, Apple, banana")
    XCTAssertEqual(ids(.bookmarks, .updated), ["c"])
    XCTAssertEqual(ids(.trash, .updated), ["c", "b", "d", "a"])
  }

  /// The search place: the engine's hits, best first, each with where it
  /// matched; the excerpt splits around the term like NotesList.svelte `highlight`.
  func testSearchRowsRankAndCarryTheMatch() {
    var groceries = note("a", "Groceries", created: "2026-01-01T00:00:00.000Z", updated: "2026-01-01T00:00:00.000Z")
    groceries.content = "- [ ] oat milk\n- [ ] coffee beans\n"
    var cafes = note("b", "Coffee places", created: "2026-01-02T00:00:00.000Z", updated: "2026-01-02T00:00:00.000Z")
    cafes.content = "none yet\n"
    var other = note("c", "Ideas", created: "2026-01-03T00:00:00.000Z", updated: "2026-01-03T00:00:00.000Z")
    other.content = "nothing here\n"
    let notes = [groceries, cafes, other]
    let index = Knowledge.buildIndex(notes.map { NoteDocument(id: $0.id, title: $0.title, content: $0.content) })

    let rows = NotesListModel.searchRows(notes, index: index, query: "coffee")
    XCTAssertEqual(rows.map(\.id), ["b", "a"], "a title match outranks a match in the text")
    XCTAssertEqual(rows.last?.excerpt, "coffee beans")
    XCTAssertEqual(rows.last?.offset, ("- [ ] oat milk\n- [ ] " as NSString).length)
    XCTAssertEqual(NotesListModel.searchRows(notes, index: index, query: "zebra").count, 0)

    let parts = NotesListModel.highlight("Coffee and more coffee.", term: " \"coffee\" ")
    XCTAssertEqual(parts.map(\.text), ["Coffee", " and more ", "coffee", "."])
    XCTAssertEqual(parts.map(\.match), [true, false, true, false])
    XCTAssertEqual(NotesListModel.highlight("plain", term: "  ").map(\.text), ["plain"])
  }

  func testTheSortIsRememberedUnderTheSharedKey() {
    let list = NotesListModel()
    XCTAssertEqual(list.sort, .updated)
    list.sort = .title
    XCTAssertEqual(UserDefaults.standard.string(forKey: "twozero.notes.sort"), "title")
    XCTAssertEqual(NotesListModel().sort, .title)
    XCTAssertEqual(NoteSort.allCases.map(\.label), ["file name (a to z)", "modified time (new to old)", "created time (new to old)"])
  }

  /// The golden comparisons stand on this helper: prove it sees differences.
  func testTheJSONComparisonSeesDifferences() {
    let a: [String: Any] = ["n": 1, "s": "x", "list": [["k": true, "gone": NSNull()]]]
    XCTAssertNil(JSONDiff.first(a, ["n": Int64(1), "s": "x", "list": [["k": true]]]), "a null and a missing key are the same")
    XCTAssertEqual(JSONDiff.first(a, ["n": 2, "s": "x", "list": [["k": true]]]), "$.n: expected 1, got 2")
    XCTAssertEqual(JSONDiff.first(a, ["n": 1, "s": "y", "list": [["k": true]]]), "$.s: expected \"x\", got \"y\"")
    XCTAssertNotNil(JSONDiff.first(a, ["n": 1, "s": "x", "list": [["k": false]]]))
    XCTAssertNotNil(JSONDiff.first(a, ["n": 1, "s": "x", "list": [] as [Any]]))
    XCTAssertNotNil(JSONDiff.first(a, ["n": 1, "s": "x", "list": [["k": true, "extra": 1]]]))
    XCTAssertNotNil(JSONDiff.first(a, ["n": 1, "list": [["k": true]]]))
    XCTAssertNotNil(JSONDiff.first(["v": "1"], ["v": 1]))
  }

  func testTheSyncPillSaysWhatIsGoingOn() {
    var sync = SyncSnapshot()
    let now = Date(timeIntervalSince1970: 10_000)
    XCTAssertEqual(SyncPill.label(shown: .pending, sync: sync, now: now), "waiting to sync")
    sync.progress = .init(done: 24, total: 126)
    XCTAssertEqual(SyncPill.label(shown: .pulling, sync: sync, now: now), "syncing… 24/126")
    sync.progress = nil
    XCTAssertEqual(SyncPill.label(shown: .pushing, sync: sync, now: now), "syncing…")
    sync.errorKind = .token
    XCTAssertEqual(SyncPill.label(shown: .error, sync: sync, now: now), "api token rejected · check settings")
    sync.errorKind = .other
    XCTAssertEqual(SyncPill.label(shown: .error, sync: sync, now: now), "saved locally · retry sync")
    XCTAssertEqual(SyncPill.label(shown: .idle, sync: sync, now: now), "synced")
    sync.lastSyncedAt = now.addingTimeInterval(-30)
    XCTAssertEqual(SyncPill.label(shown: .idle, sync: sync, now: now), "synced · just now")
    sync.lastSyncedAt = now.addingTimeInterval(-120)
    XCTAssertEqual(SyncPill.label(shown: .idle, sync: sync, now: now), "synced · 2m ago")
    sync.lastSyncedAt = now.addingTimeInterval(-3 * 3600)
    XCTAssertEqual(SyncPill.label(shown: .idle, sync: sync, now: now), "synced · 3h ago")
    sync.lastSyncedAt = now.addingTimeInterval(-3 * 86400)
    XCTAssertEqual(SyncPill.label(shown: .idle, sync: sync, now: now), "synced · 3d ago")
  }
}
