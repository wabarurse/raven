import XCTest
@testable import ravenNotes

/// "Delete forever" of a note must reach the server before the row is allowed to go,
/// or the note stays on the server (and other apps) and a later pull brings it back.
/// Not part of the TypeScript golden fixtures: the engine those came from hard-deleted
/// the row at once (this is the fix), so these are the app's own scripted scenarios.
final class DeleteForeverTests: XCTestCase {
  private static let old = "2026-11-01T08:00:00.000Z"

  /// A note the server already has (acknowledged: `base_updated_at` set).
  private func seedSynced(_ stack: TestStack, id: String = "n1", deleted: Bool = false, dirty: Bool = false) throws {
    try stack.insert("notes", [[
      "id": id, "title": "Keep out", "content": "secret", "is_pinned": 0, "is_public": 0, "is_deleted": deleted ? 1 : 0,
      "created_at": Self.old, "updated_at": Self.old, "base_updated_at": Self.old, "dirty": dirty ? 1 : 0,
    ]])
  }

  private func row(_ stack: TestStack, _ id: String = "n1") throws -> Row? {
    try stack.db.get("SELECT * FROM notes WHERE id = ?", [id])
  }

  private func visible(_ stack: TestStack) throws -> [String] {
    try stack.repo.listNotes().map(\.id) + stack.repo.listTrashedNotes().map(\.id)
  }

  private func pushReply(_ notes: Any = "$echo") -> [String: Any] {
    ["data": ["applied": ["notes": 1, "files": 0], "notes": notes]]
  }

  private func pullReply(cursor: String, _ notes: [[String: Any]]) -> [String: Any] {
    ["data": ["cursor": cursor, "notes": notes, "files": [] as [Any]]]
  }

  /// The server's row for `id`, as the pull and the push answer carry it.
  private func wire(_ id: String = "n1", deleted: Bool, at updatedAt: String, content: String = "secret") -> [String: Any] {
    ["id": id, "title": "Keep out", "content": content, "isPinned": false, "isPublic": false, "isDeleted": deleted,
     "createdAt": Self.old, "updatedAt": updatedAt]
  }

  private func pushedNotes(_ stack: TestStack) -> [[String: Any]] {
    stack.server.requests
      .filter { ($0["url"] as? String)?.hasSuffix("/api/sync/push") == true }
      .flatMap { (($0["body"] as? [String: Any])?["notes"] as? [[String: Any]]) ?? [] }
  }

  // MARK: case 1: the server never heard of the note

  func testANoteThatNeverReachedTheServerIsDeletedAtOnce() async throws {
    let stack = try TestStack()
    let note = try stack.repo.createNote(title: "scratch")
    try stack.repo.deleteNote(note.id)
    try stack.repo.hardDeleteNote(note.id)
    XCTAssertNil(try row(stack, note.id), "nothing to tell the server: the row goes at once")
    XCTAssertEqual(stack.engine.countPending(), 0)
    stack.server.script()
    let pushed = try await stack.engine.push()
    XCTAssertFalse(pushed)
    XCTAssertEqual(stack.server.requests.count, 0)
  }

  // MARK: first push attempted but never acknowledged

  /// The first push reached the server, the answer was lost: `base_updated_at` is still NULL,
  /// but the note may be on the server, so a plain delete would let the next pull bring it back.
  func testALostFirstPushAnswerThenDeleteForeverStillTellsTheServer() async throws {
    let stack = try TestStack()
    try stack.insert("sync_state", [["key": "revision_cursor", "value": "5"]])
    let note = try stack.repo.createNote(title: "scratch", content: "sent once")
    stack.server.script(replies: [["network": true]])
    await stack.engine.syncNow()
    XCTAssertNil(try XCTUnwrap(try row(stack, note.id)).optString("base_updated_at"), "no acknowledgement")
    XCTAssertEqual(pushedNotes(stack).count, 1, "but it was sent")

    try stack.repo.deleteNote(note.id)
    try stack.repo.hardDeleteNote(note.id)
    let held = try XCTUnwrap(try row(stack, note.id), "not deleted at once")
    XCTAssertTrue(held.bool("purge_pending"))
    XCTAssertTrue(held.bool("dirty"))
    XCTAssertEqual(try visible(stack), [])
    let sentAt = held.string("updated_at")

    // The server has the live first version; the delete (newer) wins there, and the pull offers it back as deleted.
    stack.server.script(replies: [pushReply(), pullReply(cursor: "9", [wire(note.id, deleted: true, at: sentAt, content: "sent once")])])
    await stack.engine.syncNow()
    XCTAssertEqual(pushedNotes(stack).first?["isDeleted"] as? Bool, true)
    XCTAssertNil(try row(stack, note.id))
    XCTAssertEqual(try visible(stack), [], "not in the trash either")
    XCTAssertEqual(try stack.db.get("SELECT COUNT(*) AS n FROM note_push_attempts")?.int("n"), 0, "its mark went with the row")
  }

  /// A push that failed before the answer (even a 500) still counts as an attempt.
  func testAnyPushAttemptMarksTheNote() async throws {
    let stack = try TestStack()
    let note = try stack.repo.createNote(title: "scratch")
    stack.server.script(replies: [["status": 500]])
    await stack.engine.syncNow()
    XCTAssertNotNil(try stack.db.get("SELECT 1 FROM note_push_attempts WHERE id = ?", [note.id]))
    try stack.repo.hardDeleteNote(note.id)
    XCTAssertTrue(try XCTUnwrap(try row(stack, note.id)).bool("purge_pending"))
  }

  /// A push that dies on an attachment upload never sent its manifest: no mark, so a note
  /// deleted forever afterwards still goes at once.
  func testAPushThatFailsOnABlobBeforeTheManifestMarksNothing() async throws {
    let stack = try TestStack()
    let note = try stack.repo.createNote(title: "scratch")
    _ = try stack.repo.createFile(name: "a.png", mimeType: "image/png", bytes: Data("png".utf8))
    stack.server.script(blobFail: [["match": "/blob", "status": 500]])
    await stack.engine.syncNow()
    XCTAssertFalse(pushedNotes(stack).contains { $0["id"] as? String == note.id }, "the manifest never left")
    XCTAssertNil(try stack.db.get("SELECT 1 AS one FROM note_push_attempts WHERE id = ?", [note.id]))
    try stack.repo.deleteNote(note.id)
    try stack.repo.hardDeleteNote(note.id)
    XCTAssertNil(try row(stack, note.id))
  }

  /// A note that no push was ever attempted for (offline from the start, or the push is not
  /// due yet) is provably local-only: deleted at once, nothing sent, no mark left.
  func testANoteNoPushWasEverAttemptedForIsDeletedAtOnce() async throws {
    let stack = try TestStack()
    let kept = try stack.repo.createNote(title: "kept")
    let note = try stack.repo.createNote(title: "scratch")
    try stack.repo.deleteNote(note.id)
    try stack.repo.hardDeleteNote(note.id)
    XCTAssertNil(try row(stack, note.id))
    XCTAssertEqual(try stack.db.get("SELECT COUNT(*) AS n FROM note_push_attempts")?.int("n"), 0)
    stack.server.script(replies: [pushReply()])
    _ = try await stack.engine.push()
    XCTAssertEqual(pushedNotes(stack).map { $0["id"] as? String }, [kept.id], "only the other note goes out")
  }

  /// The server never saw the note: it takes the delete as a new row that is already deleted
  /// (INSERT ... deleted_at, no conflict copy since there is nothing to displace) and answers
  /// with it as canonical. The client has to treat that like any confirmed delete.
  func testTheServerThatNeverSawTheNoteAnswersWithTheDeletedRow() async throws {
    let stack = try TestStack()
    try stack.insert("sync_state", [["key": "revision_cursor", "value": "5"]])
    let note = try stack.repo.createNote(title: "scratch", content: "never arrived")
    stack.server.script(replies: [["network": true]])   // the first push never reached the server this time
    await stack.engine.syncNow()
    try stack.repo.deleteNote(note.id)
    try stack.repo.hardDeleteNote(note.id)
    let sentAt = try XCTUnwrap(try row(stack, note.id)).string("updated_at")

    stack.server.script(replies: [pushReply(), pullReply(cursor: "9", [wire(note.id, deleted: true, at: sentAt, content: "never arrived")])])
    await stack.engine.syncNow()
    let sent = try XCTUnwrap(pushedNotes(stack).first)
    XCTAssertEqual(sent["isDeleted"] as? Bool, true)
    XCTAssertNil(sent["baseUpdatedAt"] as? String, "a first sight for the server: no base")
    XCTAssertNil(try row(stack, note.id), "the deleted answer confirmed it, the pull passed it")
    XCTAssertEqual(try visible(stack), [])
    XCTAssertEqual(stack.engine.countPending(), 0)
    XCTAssertEqual(try NotesSchema.syncState(stack.db, SyncEngine.cursorKey), "9")
  }

  /// Notes that are unacknowledged when the store upgrades to v6 cannot be proven unsent.
  func testTheV6MigrationMarksTheNotesThatAreNotAcknowledged() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("raven-v5-\(UUID().uuidString)/twozero.db")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let db = try SQLiteDatabase(url: url)
    for index in 0..<5 { try db.exec(NotesSchema.migrations[index]) }
    try db.exec("PRAGMA user_version = 5")
    try db.run("INSERT INTO notes (id, title, content, created_at, updated_at, base_updated_at, dirty) VALUES ('acked', 'A', 'x', ?, ?, ?, 0)", [Self.old, Self.old, Self.old])
    try db.run("INSERT INTO notes (id, title, content, created_at, updated_at, dirty) VALUES ('unacked', 'B', 'y', ?, ?, 1)", [Self.old, Self.old])
    try NotesSchema.migrate(db)
    XCTAssertEqual(db.userVersion, 6)
    XCTAssertEqual(try db.all("SELECT id FROM note_push_attempts").map { $0.string("id") }, ["unacked"])
  }

  // MARK: case 1 while its first push is in flight

  /// The note's first push is on the wire when the owner trashes it and deletes it forever:
  /// `base_updated_at` is still NULL so the row went at once, yet the server now has it.
  func testADeleteForeverDuringTheFirstPushStillReachesTheServer() async throws {
    let stack = try TestStack()
    let note = try stack.repo.createNote(title: "scratch")
    let deleteForever: [String: Any] = ["sql": "DELETE FROM notes WHERE id = ?", "params": [note.id]]
    var push = pushReply()
    push["during"] = [deleteForever]
    stack.server.script(replies: [push])
    _ = try await stack.engine.push()

    let tombstone = try XCTUnwrap(try row(stack, note.id), "the server has the note: a tombstone carries the delete")
    XCTAssertTrue(tombstone.bool("purge_pending"))
    XCTAssertTrue(tombstone.bool("is_deleted"))
    XCTAssertTrue(tombstone.bool("dirty"))
    let sentAt = try XCTUnwrap(pushedNotes(stack).first?["updatedAt"] as? String)
    XCTAssertEqual(tombstone.optString("base_updated_at"), sentAt, "on top of the revision the server holds")
    XCTAssertEqual(try visible(stack), [])

    // The next sync sends the delete, then the pull that passes it clears the row.
    stack.server.script(replies: [pushReply(), pullReply(cursor: "3", [])])
    await stack.engine.syncNow()
    let sent = pushedNotes(stack)
    XCTAssertEqual(sent.first?["isDeleted"] as? Bool, true)
    XCTAssertEqual(sent.first?["baseUpdatedAt"] as? String, sentAt)
    XCTAssertNil(try row(stack, note.id), "confirmed before the pull went out: that pull clears it")
    XCTAssertEqual(try visible(stack), [])
  }

  /// Same, but the push in flight already carried the trash: the server holds the delete,
  /// so nothing more is sent and the pull offering the deleted row must not refill the trash.
  func testADeleteForeverWhileTheTrashIsBeingPushedNeverLandsBackInTheTrash() async throws {
    let stack = try TestStack()
    try stack.insert("sync_state", [["key": "revision_cursor", "value": "5"]])
    let note = try stack.repo.createNote(title: "scratch")
    try stack.repo.deleteNote(note.id)
    var push = pushReply()
    push["during"] = [["sql": "DELETE FROM notes WHERE id = ?", "params": [note.id]] as [String: Any]]
    stack.server.script(replies: [push])
    _ = try await stack.engine.push()

    let tombstone = try XCTUnwrap(try row(stack, note.id))
    XCTAssertTrue(tombstone.bool("purge_pending"))
    XCTAssertFalse(tombstone.bool("dirty"), "the server already has the delete")
    let sentAt = try XCTUnwrap(pushedNotes(stack).first?["updatedAt"] as? String)

    stack.server.script(replies: [pullReply(cursor: "9", [wire(note.id, deleted: true, at: sentAt)])])
    _ = try await stack.engine.pull()
    XCTAssertEqual(try visible(stack), [])
    XCTAssertNil(try row(stack, note.id))
  }

  // MARK: case 2: the server has the note

  func testASyncedNoteIsHiddenAtOnceAndItsDeleteIsPushedBeforeTheRowGoes() async throws {
    let stack = try TestStack()
    try seedSynced(stack)
    try stack.insert("sync_state", [["key": "revision_cursor", "value": "5"]])
    try stack.repo.deleteNote("n1")
    try stack.repo.hardDeleteNote("n1")

    let held = try XCTUnwrap(try row(stack))
    XCTAssertTrue(held.bool("purge_pending"))
    XCTAssertTrue(held.bool("dirty"), "still queued: the server has not heard of the delete yet")
    XCTAssertTrue(held.bool("is_deleted"))
    XCTAssertEqual(try visible(stack), [], "hidden from the list and the trash")
    XCTAssertNil(try stack.repo.getNote("n1"))
    XCTAssertEqual(stack.engine.countPending(), 1)

    // The server keeps the delete (what it was sent), then the pull offers that row again.
    let sentAt = held.string("updated_at")
    stack.server.script(replies: [pushReply(), pullReply(cursor: "9", [wire(deleted: true, at: sentAt)])])
    await stack.engine.syncNow()

    let sent = pushedNotes(stack)
    XCTAssertEqual(sent.count, 1)
    XCTAssertEqual(sent.first?["id"] as? String, "n1")
    XCTAssertEqual(sent.first?["isDeleted"] as? Bool, true, "the server learns of the delete")
    XCTAssertNil(try row(stack), "gone once the server confirmed and the pull went past it")
    XCTAssertEqual(try visible(stack), [], "the pull did not put it back in the trash")
    XCTAssertEqual(try NotesSchema.syncState(stack.db, SyncEngine.cursorKey), "9")
    XCTAssertEqual(stack.engine.countPending(), 0)

    // And it stays gone.
    stack.server.script(replies: [pullReply(cursor: "10", [])])
    _ = try await stack.engine.pull()
    XCTAssertNil(try row(stack))
  }

  func testAnUnsyncedTrashAndThePurgeGoOutAsOneDelete() async throws {
    // trashed offline, then deleted forever offline: one push carries is_deleted = 1
    let stack = try TestStack()
    try seedSynced(stack)
    try stack.repo.deleteNote("n1")
    let trashedAt = try XCTUnwrap(try row(stack)).string("updated_at")
    try stack.repo.hardDeleteNote("n1")
    XCTAssertEqual(try XCTUnwrap(try row(stack)).string("updated_at"), trashedAt, "a trash already queued keeps its stamp")
    stack.server.script(replies: [pushReply()])
    _ = try await stack.engine.push()
    XCTAssertEqual(pushedNotes(stack).count, 1)
    let tombstone = try XCTUnwrap(try row(stack))
    XCTAssertTrue(tombstone.bool("purge_pending"))
    XCTAssertFalse(tombstone.bool("dirty"), "the server confirmed; nothing left to push")
  }

  func testADeleteForeverOnALiveSyncedNoteSendsTheDeleteToo() async throws {
    let stack = try TestStack()
    try seedSynced(stack)
    try stack.repo.hardDeleteNote("n1")
    XCTAssertEqual(try visible(stack), [])
    stack.server.script(replies: [pushReply()])
    _ = try await stack.engine.push()
    XCTAssertEqual(pushedNotes(stack).first?["isDeleted"] as? Bool, true)
  }

  func testATrashThatAlreadySyncedLeavesAHiddenTombstoneThatTheNextPullClears() async throws {
    let stack = try TestStack()
    try seedSynced(stack, deleted: true)
    try stack.insert("sync_state", [["key": "revision_cursor", "value": "5"]])
    try stack.repo.hardDeleteNote("n1")
    // Hidden, nothing to push. Not deleted yet: a pull that failed after the push can
    // leave the cursor behind the delete, and that pull would hand the row back.
    let tombstone = try XCTUnwrap(try row(stack))
    XCTAssertTrue(tombstone.bool("purge_pending"))
    XCTAssertFalse(tombstone.bool("dirty"))
    XCTAssertEqual(try visible(stack), [])
    XCTAssertEqual(stack.engine.countPending(), 0)
    stack.server.script()
    let pushed = try await stack.engine.push()
    XCTAssertFalse(pushed, "the server already has the delete: no request")
    XCTAssertEqual(stack.server.requests.count, 0)

    stack.server.script(replies: [pullReply(cursor: "6", [wire(deleted: true, at: Self.old)])])
    _ = try await stack.engine.pull()
    XCTAssertNil(try row(stack))
    XCTAssertEqual(try visible(stack), [])
  }

  // MARK: a pull never resurrects it

  func testAPullDoesNotBringAPendingPurgeBack() async throws {
    let stack = try TestStack()
    try seedSynced(stack)
    try stack.insert("sync_state", [["key": "revision_cursor", "value": "5"]])
    try stack.repo.deleteNote("n1")
    try stack.repo.hardDeleteNote("n1")
    let before = try XCTUnwrap(try row(stack)).values

    // Pull alone (the push has not happened): the server still offers the live note.
    stack.server.script(replies: [pullReply(cursor: "9", [wire(deleted: false, at: "2026-11-02T08:00:00.000Z", content: "older server copy")])])
    _ = try await stack.engine.pull()
    XCTAssertJSONEqual(before, try XCTUnwrap(try row(stack)).values, "the row is untouched")
    XCTAssertEqual(try visible(stack), [])
    XCTAssertEqual(try NotesSchema.syncState(stack.db, SyncEngine.cursorKey), "5", "the cursor waits for the push, so the row is offered again")
  }

  func testAPullAfterTheConfirmedPushButBeforeTheRowWentDoesNotShowItInTheTrash() async throws {
    let stack = try TestStack()
    try seedSynced(stack)
    try stack.insert("sync_state", [["key": "revision_cursor", "value": "5"]])
    try stack.repo.deleteNote("n1")
    try stack.repo.hardDeleteNote("n1")
    let sentAt = try XCTUnwrap(try row(stack)).string("updated_at")

    // push confirmed, then the pull fails (offline): a hidden tombstone, cursor still behind the delete
    stack.server.script(replies: [pushReply(), ["network": true]])
    await stack.engine.syncNow()
    let tombstone = try XCTUnwrap(try row(stack))
    XCTAssertTrue(tombstone.bool("purge_pending"))
    XCTAssertFalse(tombstone.bool("dirty"))
    XCTAssertEqual(try NotesSchema.syncState(stack.db, SyncEngine.cursorKey), "5")
    XCTAssertEqual(try visible(stack), [])

    // The pull that finally works returns the deleted row: it must not land in the trash.
    stack.server.script(replies: [pullReply(cursor: "9", [wire(deleted: true, at: sentAt)])])
    _ = try await stack.engine.pull()
    XCTAssertEqual(try visible(stack), [])
    XCTAssertNil(try row(stack))
  }

  func testANewerEditFromAnotherDeviceBeatsAPendingPurge() async throws {
    // The server kept another device's later edit: the note comes back with that text.
    let stack = try TestStack()
    try seedSynced(stack)
    try stack.repo.deleteNote("n1")
    try stack.repo.hardDeleteNote("n1")
    let newer = "2099-01-01T00:00:00.000Z"
    stack.server.script(replies: [pushReply([wire(deleted: false, at: newer, content: "typed on the iPad")]), pullReply(cursor: "9", [])])
    await stack.engine.syncNow()
    let back = try XCTUnwrap(try row(stack))
    XCTAssertFalse(back.bool("purge_pending"))
    XCTAssertFalse(back.bool("is_deleted"))
    XCTAssertEqual(try stack.repo.getNote("n1")?.content, "typed on the iPad")
  }

  func testARemoteRestoreAfterAConfirmedPurgeIsNotLost() async throws {
    let stack = try TestStack()
    try seedSynced(stack, deleted: true)
    try stack.repo.hardDeleteNote("n1")
    stack.server.script(replies: [pullReply(cursor: "9", [wire(deleted: false, at: "2099-01-01T00:00:00.000Z", content: "restored elsewhere")])])
    _ = try await stack.engine.pull()
    XCTAssertEqual(try stack.repo.getNote("n1")?.content, "restored elsewhere")
    XCTAssertFalse(try XCTUnwrap(try row(stack)).bool("purge_pending"))
  }

  // MARK: crash between the push and the purge

  func testALostPushAnswerLeavesTheRowHiddenAndTheDeleteIsSentAgain() async throws {
    let stack = try TestStack()
    try seedSynced(stack)
    try stack.insert("sync_state", [["key": "revision_cursor", "value": "5"]])
    try stack.repo.deleteNote("n1")
    try stack.repo.hardDeleteNote("n1")
    let sentAt = try XCTUnwrap(try row(stack)).string("updated_at")

    // The server took the push, the answer never arrived (the app was killed / went offline).
    stack.server.script(replies: [["network": true]])
    await stack.engine.syncNow()
    let stuck = try XCTUnwrap(try row(stack))
    XCTAssertTrue(stuck.bool("purge_pending"))
    XCTAssertTrue(stuck.bool("dirty"), "unconfirmed: still queued")
    XCTAssertEqual(try visible(stack), [])

    // Next launch: a fresh engine on the same store sends it again, then pulls the server's copy.
    let relaunched = SyncEngine(db: stack.db, blobs: stack.server, api: stack.server, clock: stack.clock, baseUrl: { TestStack.base })
    stack.server.script(replies: [pushReply(), pullReply(cursor: "9", [wire(deleted: true, at: sentAt)])])
    await relaunched.syncNow()
    XCTAssertEqual(pushedNotes(stack).first?["isDeleted"] as? Bool, true)
    XCTAssertNil(try row(stack))
    XCTAssertEqual(try visible(stack), [])
  }

  func testAKillBetweenTheConfirmedPushAndThePullKeepsItHiddenAndFinishesOnTheNextLaunch() async throws {
    let stack = try TestStack()
    try seedSynced(stack)
    try stack.insert("sync_state", [["key": "revision_cursor", "value": "5"]])
    try stack.repo.deleteNote("n1")
    try stack.repo.hardDeleteNote("n1")
    let sentAt = try XCTUnwrap(try row(stack)).string("updated_at")

    stack.server.script(replies: [pushReply()])
    _ = try await stack.engine.push()   // the app dies right here
    let tombstone = try XCTUnwrap(try row(stack))
    XCTAssertTrue(tombstone.bool("purge_pending"))
    XCTAssertFalse(tombstone.bool("dirty"))
    XCTAssertEqual(try visible(stack), [])

    let relaunched = SyncEngine(db: stack.db, blobs: stack.server, api: stack.server, clock: stack.clock, baseUrl: { TestStack.base })
    stack.server.script(replies: [pullReply(cursor: "9", [wire(deleted: true, at: sentAt)])])
    _ = try await relaunched.pull()
    XCTAssertNil(try row(stack))
    XCTAssertEqual(try visible(stack), [])
    XCTAssertEqual(stack.server.requests.count, 1, "no push this time: the server already has the delete")
  }

  // MARK: the other doors

  func testADeletedForeverNoteCannotBeRestored() throws {
    let stack = try TestStack()
    try seedSynced(stack)
    try stack.repo.deleteNote("n1")
    try stack.repo.hardDeleteNote("n1")
    try stack.repo.restoreNote("n1")
    XCTAssertEqual(try visible(stack), [])
    XCTAssertTrue(try XCTUnwrap(try row(stack)).bool("is_deleted"))
  }

  func testTheNewColumnArrivesWithAMigrationOnAStoreAtVersionFour() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("raven-v4-\(UUID().uuidString)/twozero.db")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let db = try SQLiteDatabase(url: url)
    for index in 0..<4 { try db.exec(NotesSchema.migrations[index]) }
    try db.exec("PRAGMA user_version = 4")
    try db.run("INSERT INTO notes (id, title, content, created_at, updated_at, base_updated_at, dirty) VALUES ('a', 'A', 'x', ?, ?, ?, 0)", [Self.old, Self.old, Self.old])
    try NotesSchema.setSyncState(db, "revision_cursor", "7")
    XCTAssertEqual(NotesSchema.migrations.count, 6)
    try NotesSchema.migrate(db)
    XCTAssertEqual(db.userVersion, 6)
    let migrated = try XCTUnwrap(try db.get("SELECT * FROM notes WHERE id = 'a'"))
    XCTAssertEqual(migrated.int("purge_pending"), 0)
    XCTAssertEqual(migrated.string("content"), "x")
    XCTAssertEqual(try NotesSchema.syncState(db, "revision_cursor"), "7", "v5 and v6 keep the pull cursor: no full re-download")
  }

  /// Attachments have no delete-forever (files are only ever soft-deleted: `deleteFile`),
  /// so there is no hard-delete path to fix; a deleted file still rides the next push.
  func testADeletedFileIsOnlyEverSoftDeletedAndPushed() async throws {
    let stack = try TestStack()
    let file = try stack.repo.createFile(name: "a.png", mimeType: "image/png", bytes: Data("png".utf8))
    try stack.repo.deleteFile(file.id)
    let rows = try stack.db.all("SELECT is_deleted, dirty FROM files WHERE id = ?", [file.id])
    XCTAssertEqual(rows.count, 1)
    XCTAssertTrue(rows[0].bool("is_deleted"))
    XCTAssertTrue(rows[0].bool("dirty"))
  }
}
