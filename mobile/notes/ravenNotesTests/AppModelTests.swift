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

  func testDeleteForeverOfASyncedNoteHidesItAtOnceAndKeepsTheDeleteQueued() throws {
    let app = try model()
    try app.db.run("""
      INSERT INTO notes (id, title, content, created_at, updated_at, base_updated_at, dirty)
      VALUES ('synced', 'On the server', 'x', '2026-11-01T08:00:00.000Z', '2026-11-01T08:00:00.000Z', '2026-11-01T08:00:00.000Z', 0)
      """)
    app.reload()
    XCTAssertEqual(app.notes.map(\.id), ["synced"])
    app.moveToTrash("synced")
    XCTAssertEqual(app.trashed.map(\.id), ["synced"])
    app.deleteForever("synced")
    XCTAssertEqual(app.notes, [])
    XCTAssertEqual(app.trashed, [], "gone from the trash at once")
    XCTAssertEqual(app.engine.countPending(), 1, "the delete is still queued for the server")
    XCTAssertEqual(try app.db.get("SELECT purge_pending FROM notes WHERE id = 'synced'")?.int("purge_pending"), 1)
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

  func testAnOldDomainSettingMovesToTheTailnetOnceAndKeepsTheCursor() throws {
    UserDefaults.standard.set("https://twozero-api.wq0x2e82a.com/", forKey: AppConfig.serverUrlKey)
    let app = try model()
    XCTAssertEqual(app.serverUrlSetting, AppConfig.productionServerUrl)
    XCTAssertEqual(app.serverUrl, AppConfig.productionServerUrl)
    XCTAssertEqual(UserDefaults.standard.string(forKey: AppConfig.serverUrlKey), AppConfig.productionServerUrl)
    // Same server data: its cursor is still good, so nothing is re-pulled, and typing the old domain again changes nothing.
    try NotesSchema.setSyncState(app.db, SyncEngine.cursorKey, "42")
    XCTAssertTrue(app.setServerUrl("https://twozero-api.wq0x2e82a.com"))
    XCTAssertEqual(try NotesSchema.syncState(app.db, SyncEngine.cursorKey), "42")
    // Another server is left alone.
    UserDefaults.standard.set("https://notes.example.com", forKey: AppConfig.serverUrlKey)
    XCTAssertEqual(try model().serverUrlSetting, "https://notes.example.com")
  }

  func testPublicNotesLiveOnThePublicDomainAndAPrivateServerServesItsOwn() throws {
    XCTAssertEqual(AppConfig.productionServerUrl, "https://0x2e82a.tailc92ff8.ts.net:8443")
    XCTAssertEqual(AppConfig.shareBaseUrl(server: AppConfig.productionServerUrl), "https://twozero-api.wq0x2e82a.com")
    XCTAssertEqual(AppConfig.shareBaseUrl(server: "http://localhost:8080"), "http://localhost:8080")
    UserDefaults.standard.set(AppConfig.productionServerUrl, forKey: AppConfig.serverUrlKey)
    XCTAssertEqual(try model().shareUrl("abc-1")?.absoluteString, "https://twozero-api.wq0x2e82a.com/abc-1")
  }

  func testAFileTheNoteNamesByTheOldDomainIsFetchedFromTheCurrentServer() throws {
    let old = "https://twozero-api.wq0x2e82a.com/api/files/11111111-1111-4111-8111-111111111111/content"
    XCTAssertEqual(Attachments.id(of: old), "11111111-1111-4111-8111-111111111111")
    UserDefaults.standard.set(AppConfig.productionServerUrl, forKey: AppConfig.serverUrlKey)
    let app = try model()
    XCTAssertEqual(app.fileUrl("11111111-1111-4111-8111-111111111111"), "https://0x2e82a.tailc92ff8.ts.net:8443/api/files/11111111-1111-4111-8111-111111111111/content")
  }

  func testAServerThatDoesNotAnswerReadsAsOffTheTailnet() {
    XCTAssertTrue(ApiAuth.isUnreachable(ApiError(status: 0, message: "network error", isNetwork: true)))
    XCTAssertTrue(ApiAuth.isUnreachable(URLError(.timedOut)))
    XCTAssertFalse(ApiAuth.isUnreachable(URLError(.cancelled)))
    XCTAssertFalse(ApiAuth.isUnreachable(ApiError(status: 500, message: "boom")))
    var sync = SyncSnapshot()
    sync.errorKind = .unreachable
    XCTAssertEqual(sync.errorLabel, "can't reach server \u{2014} on tailscale?")
    XCTAssertEqual(SyncPill.label(shown: .error, sync: sync, now: Date()), "saved locally · can't reach server \u{2014} on tailscale?")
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
    let groups = NotesListModel.groups(notes, sort: .updated)
    XCTAssertEqual(groups.pinned.map(\.id), ["c"])
    XCTAssertEqual(groups.rest.map(\.id), ["b", "d", "a"])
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

  // MARK: Attachments

  /// attachmentTypes.ts / attachments.ts: what a file is, which file a URL
  /// points at, and the embed a note gets for it.
  func testAttachmentKindsIdsAndEmbedsMatchTheEngine() {
    XCTAssertEqual(Attachments.inferredMime("a.PNG"), "image/png")
    XCTAssertEqual(Attachments.inferredMime("a.png?x=1#y", "application/octet-stream"), "image/png")
    XCTAssertEqual(Attachments.inferredMime("a.png", "Image/HEIC"), "image/heic", "a given type wins over the name")
    XCTAssertEqual(Attachments.inferredMime("notes"), "application/octet-stream")
    XCTAssertEqual(Attachments.kind(mime: "", name: "clip.mov"), .video)
    XCTAssertEqual(Attachments.kind(mime: "application/pdf"), .pdf)
    XCTAssertEqual(Attachments.kind(mime: "image/svg+xml"), .image)
    XCTAssertNil(Attachments.kind(mime: "text/plain", name: "a.txt"))

    XCTAssertEqual(Attachments.id(of: "file:abc-123"), "abc-123")
    XCTAssertEqual(Attachments.id(of: "file:abc#page=2"), "abc")
    XCTAssertEqual(Attachments.id(of: "http://h:1/api/files/11111111-1111-4111-8111-111111111111/content"), "11111111-1111-4111-8111-111111111111")
    XCTAssertEqual(Attachments.id(of: "http://minio/bucket/files/abc/original.PNG?sig=1"), "abc")
    XCTAssertNil(Attachments.id(of: "http://h/api/files/abc/thumbnail"))
    XCTAssertNil(Attachments.id(of: "https://example.com/picture.png"))

    let url = "http://h/api/files/1/content"
    XCTAssertEqual(Attachments.markdown(name: "a [b].png", url: url, mimeType: "image/png"), "![a  b .png](\(url))")
    XCTAssertEqual(Attachments.markdown(name: "doc.PDF", url: url, mimeType: "application/octet-stream"), "![📄 doc.PDF](\(url) \"open:\(url)\")")
    XCTAssertEqual(Attachments.markdown(name: "clip.mov", url: "http://h/a b", mimeType: ""), "![clip.mov](http://h/a%20b \"video\")")
  }

  /// The same inputs through the TypeScript engine (golden/cases/attachments.json
  /// → golden/expected/attachments.json, frozen fixtures).
  func testAttachmentsMatchTheEngineOnTheGoldenCases() throws {
    let cases = try XCTUnwrap(try Golden.notes("cases/attachments.json") as? [String: Any])
    let expected = try XCTUnwrap(try Golden.notes("expected/attachments.json") as? [String: Any])
    let mimes = try XCTUnwrap(cases["mimes"] as? [[Any]])
    let kinds = try XCTUnwrap(cases["kinds"] as? [[String]])
    let ids = try XCTUnwrap(cases["ids"] as? [String])
    let files = try XCTUnwrap(cases["markdown"] as? [[String: String]])
    XCTAssertEqual([mimes.count, kinds.count, ids.count, files.count], [7, 7, 12, 6], "every case is replayed")
    let actual: [String: Any] = [
      "mimes": mimes.map { Attachments.inferredMime($0[0] as? String ?? "", $0[1] as? String) },
      "kinds": kinds.map { Attachments.kind(mime: $0[0], name: $0[1])?.rawValue as Any? ?? NSNull() },
      "ids": ids.map { Attachments.id(of: $0) as Any? ?? NSNull() },
      "markdown": files.map { Attachments.markdown(name: $0["name"] ?? "", url: $0["url"] ?? "", mimeType: $0["mimeType"] ?? "") },
    ]
    XCTAssertNil(JSONDiff.first(expected, actual))
  }

  /// AttachmentCatalog.svelte `visible`: only what the apps can show, the
  /// name containing the query whatever its case, by name.
  func testTheAttachmentListShowsViewableFilesByName() throws {
    let app = try model()
    for (name, mime) in [("Zebra.PNG", ""), ("notes.txt", "text/plain"), ("apple.pdf", "application/pdf"), ("clip.mov", "")] {
      XCTAssertNotNil(app.importFile(name: name, mimeType: Attachments.inferredMime(name, mime), bytes: Data([1])))
    }
    XCTAssertEqual(NotesListModel.attachments(app.files, query: "").map(\.name), ["apple.pdf", "clip.mov", "Zebra.PNG"])
    XCTAssertEqual(NotesListModel.attachments(app.files, query: "ZEB").map(\.name), ["Zebra.PNG"])
    XCTAssertEqual(NotesListModel.attachments(app.files, query: "notes").count, 0)
    XCTAssertNil(app.renameFile(try XCTUnwrap(app.files.first { $0.name == "clip.mov" }).id, "holiday.mov"))
    XCTAssertEqual(app.renameFile(try XCTUnwrap(app.files.first { $0.name == "apple.pdf" }).id, "a/b.pdf"), "use a file name without slashes or control characters.")
    XCTAssertEqual(NotesListModel.attachments(app.files, query: "").map(\.name), ["apple.pdf", "holiday.mov", "Zebra.PNG"])
  }

  /// Picked files become files on this phone (to upload on the next push) and
  /// embeds at the caret; the note is saved with them.
  func testImportedFilesAreEmbeddedAtTheCaretAndSaved() throws {
    let app = try model()
    let note = try XCTUnwrap(app.createNote())
    XCTAssertTrue(app.saveContent(note.id, "before\nafter"))
    let screen = NoteScreenModel(id: note.id, app: app, initialMode: .live, focusBody: false, offset: nil)
    screen.editor.textView.selectedRange = NSRange(location: 6, length: 0)

    screen.importFiles([.init(name: "pic.png", mimeType: "", bytes: Data([1, 2, 3])), .init(name: "paper.pdf", mimeType: "application/pdf", bytes: Data([4]))])

    XCTAssertEqual(app.files.map(\.name).sorted(), ["paper.pdf", "pic.png"])
    let picture = try XCTUnwrap(app.files.first { $0.name == "pic.png" })
    let paper = try XCTUnwrap(app.files.first { $0.name == "paper.pdf" })
    XCTAssertEqual(picture.mimeType, "image/png", "the type comes from the name when the picker gives none")
    XCTAssertEqual(picture.sizeBytes, 3)
    let paperUrl = app.fileUrl(paper.id)
    let expected = "before\n![pic.png](\(app.fileUrl(picture.id)))\n\n![📄 paper.pdf](\(paperUrl) \"open:\(paperUrl)\")\n\nafter"
    XCTAssertEqual(screen.editor.text, expected)
    XCTAssertNil(screen.error)

    // The editor reports a change once per run-loop turn; then leaving saves it.
    let turned = expectation(description: "the main queue turned")
    DispatchQueue.main.async { turned.fulfill() }
    wait(for: [turned], timeout: 2)
    screen.flush()
    XCTAssertEqual(app.note(note.id)?.content, expected)
    XCTAssertEqual(Attachments.id(of: app.fileUrl(picture.id)), picture.id)
  }

  // MARK: A sync landing on an open note

  /// A pull that changes the open note shows the new text and leaves the
  /// caret where it was; while typing is unsaved the stored copy never
  /// replaces it, and the typing is what gets saved.
  func testARemoteEditReachesAnOpenNoteWithoutLosingTypingOrTheCaret() throws {
    let app = try model()
    let note = try XCTUnwrap(app.createNote())
    XCTAssertTrue(app.saveContent(note.id, "one\ntwo\nthree"))
    let screen = NoteScreenModel(id: note.id, app: app, initialMode: .live, focusBody: false, offset: nil)
    screen.editor.textView.selectedRange = NSRange(location: 5, length: 0)

    /// What a pull does to a clean row: the server's copy replaces it.
    func pulled(_ content: String, at stamp: String) throws {
      try app.db.run("UPDATE notes SET content = ?, updated_at = ? WHERE id = ?", [content, stamp, note.id])
      app.reload()
      screen.noteChanged(app.note(note.id))
    }
    func turn() {
      let turned = expectation(description: "the main queue turned")
      DispatchQueue.main.async { turned.fulfill() }
      wait(for: [turned], timeout: 2)
    }

    try pulled("one\ntwo\nthree\nfour from elsewhere", at: "2030-01-01T00:00:00.000Z")
    XCTAssertEqual(screen.editor.text, "one\ntwo\nthree\nfour from elsewhere")
    XCTAssertEqual(screen.editor.textView.selectedRange, NSRange(location: 5, length: 0), "the caret did not move")

    // Typing that is not saved yet…
    screen.editor.insert("X")
    turn()
    XCTAssertEqual(screen.editor.text, "one\ntXwo\nthree\nfour from elsewhere")
    // …is never replaced by a stored copy arriving under it,
    try pulled("replaced elsewhere", at: "2030-01-02T00:00:00.000Z")
    XCTAssertEqual(screen.editor.text, "one\ntXwo\nthree\nfour from elsewhere")
    XCTAssertEqual(screen.editor.textView.selectedRange, NSRange(location: 6, length: 0))
    // and it is what leaving the note saves.
    screen.flush()
    XCTAssertEqual(app.note(note.id)?.content, "one\ntXwo\nthree\nfour from elsewhere")
    XCTAssertNil(screen.error)
  }

  func testTheSortIsRememberedUnderTheSharedKey() {
    let list = NotesListModel()
    XCTAssertEqual(list.sort, .updated)
    list.sort = .title
    XCTAssertEqual(UserDefaults.standard.string(forKey: "twozero.notes.sort"), "title")
    XCTAssertEqual(NotesListModel().sort, .title)
    XCTAssertEqual(NoteSort.allCases.map(\.label), ["Title (A to Z)", "Modified (new to old)", "Created (new to old)"])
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
