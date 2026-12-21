import XCTest
import InkCore
@testable import InkLibrary

/// Folders in the local library: what a screen shows, the rules the app checks before the server does, and an index written before folders.
final class FolderLibraryTests: XCTestCase {
  let clock = TestClock()
  var library: NotebookLibrary!

  override func setUpWithError() throws {
    library = try NotebookLibrary(root: temporaryDirectory(), now: clock.now)
  }

  func make(_ title: String, in folder: UUID? = nil) throws -> NotebookRecord {
    clock.tick()
    return try library.create(title: title, template: .gridDark, in: folder)
  }

  func testTheListingShowsOneLevelAndASearchLooksEverywhere() throws {
    let math = try library.createFolder(name: "math117")
    let sets = try library.createFolder(name: "Problem Sets", in: math.id)
    let loose = try make("Loose notes")
    let syllabus = try make("Syllabus", in: math.id)
    let set8 = try make("Problem Set 8", in: sets.id)

    var top = library.listing(in: nil)
    XCTAssertEqual(top.folders.map { $0.name }, ["math117"])
    XCTAssertEqual(top.notebooks.map { $0.id }, [loose.id])
    top = library.listing(in: math.id)
    XCTAssertEqual(top.folders.map { $0.name }, ["Problem Sets"])
    XCTAssertEqual(top.notebooks.map { $0.id }, [syllabus.id])

    let found = library.listing(in: nil, search: "set")
    XCTAssertEqual(found.notebooks.map { $0.id }, [set8.id], "a search crosses every folder")
    XCTAssertEqual(found.folders.map { $0.name }, ["Problem Sets"], "and finds folders by name")
    XCTAssertEqual(library.pathText(to: library.folderID(of: library.record(set8.id)!)), "math117 / Problem Sets")

    library.setBookmarked(set8.id, true)
    XCTAssertEqual(library.listing(in: nil, section: .bookmarked).notebooks.map { $0.id }, [set8.id], "the bookmarked tab is flat")
    XCTAssertEqual(library.notebookCounts()[math.id], 2, "a folder counts what is inside it at any depth")
    XCTAssertEqual(library.notebookCounts()[sets.id], 1)
  }

  func testMovingNotebooksAndFoldersAroundObeysTheRules() throws {
    let a = try library.createFolder(name: "A")
    let b = try library.createFolder(name: "B", in: a.id)
    let c = try library.createFolder(name: "C", in: b.id)
    let note = try make("n")

    try library.moveNotebook(note.id, to: c.id)
    XCTAssertEqual(library.record(note.id)?.folderID, c.id)
    XCTAssertTrue(library.record(note.id)!.sync.dirty)
    XCTAssertThrowsError(try library.moveNotebook(note.id, to: UUID()), "a folder that does not exist")
    try library.moveNotebook(note.id, to: nil)
    XCTAssertNil(library.record(note.id)?.folderID)

    XCTAssertThrowsError(try library.moveFolder(a.id, to: c.id)) { XCTAssertEqual($0 as? NotebookLibrary.Failure, .folderCycle) }
    XCTAssertThrowsError(try library.moveFolder(a.id, to: a.id)) { XCTAssertEqual($0 as? NotebookLibrary.Failure, .folderCycle) }
    XCTAssertThrowsError(try library.createFolder(name: "b", in: a.id)) { XCTAssertEqual($0 as? NotebookLibrary.Failure, .folderNameTaken("b")) }
    XCTAssertThrowsError(try library.createFolder(name: "   ")) { XCTAssertEqual($0 as? NotebookLibrary.Failure, .emptyFolderName) }
    _ = try library.createFolder(name: "b")
    XCTAssertThrowsError(try library.moveFolder(b.id, to: nil), "a sibling at the top already has that name")
    try library.renameFolder(c.id, to: "Deep")
    XCTAssertEqual(library.folder(c.id)?.name, "Deep")
    XCTAssertThrowsError(try library.renameFolder(a.id, to: "B"), "the top already has a folder called b: case does not make names different")
  }

  func testTheTreeIsAtMost32LevelsDeep() throws {
    var parent: UUID?
    for level in 1...32 { parent = try library.createFolder(name: "l\(level)", in: parent).id }
    XCTAssertThrowsError(try library.createFolder(name: "l33", in: parent)) { XCTAssertEqual($0 as? NotebookLibrary.Failure, .folderTooDeep) }
    let loose = try library.createFolder(name: "loose")
    let top = library.folders.first { $0.name == "l1" }!
    XCTAssertThrowsError(try library.moveFolder(top.id, to: loose.id), "moving a 32-level subtree under another folder")
  }

  func testDeletingAFolderMovesItsContentsUpOrDeletesThem() throws {
    let a = try library.createFolder(name: "A")
    let b = try library.createFolder(name: "B", in: a.id)
    _ = try library.createFolder(name: "B", in: nil)
    let inA = try make("in A", in: a.id)
    let inB = try make("in B", in: b.id)

    library.deleteFolder(a.id)
    XCTAssertNil(library.folderOf(a.id), "the folder is gone")
    XCTAssertEqual(library.folderID(of: library.record(inA.id)!), nil, "its notebook goes to its parent: the top")
    XCTAssertEqual(library.folderID(of: library.record(inB.id)!), b.id, "a deeper notebook stays in its folder")
    XCTAssertEqual(library.folder(b.id)?.name, "B 2", "its subfolder goes up and a taken name gets a suffix")
    XCTAssertNil(library.folder(b.id)?.parentID)
    XCTAssertEqual(library.allFolders.filter { $0.id == a.id }.count, 0, "never synced: no tombstone to send")

    library.deleteFolder(b.id, contents: true)
    XCTAssertNil(library.record(inB.id), "the notebook inside went with it")
    XCTAssertNotNil(library.record(inA.id))
  }

  func testAnIndexFromBeforeFoldersStillOpens() throws {
    let note = try make("old")
    library.flushForTests()
    let file = library.root.appendingPathComponent(NotebookLibrary.indexName)
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    json.removeValue(forKey: "folders")
    var notebooks = try XCTUnwrap(json["notebooks"] as? [[String: Any]])
    notebooks[0].removeValue(forKey: "folderID")
    json["notebooks"] = notebooks
    try JSONSerialization.data(withJSONObject: json).write(to: file)
    let reopened = try NotebookLibrary(root: library.root, now: clock.now)
    XCTAssertEqual(reopened.records.map { $0.id }, [note.id])
    XCTAssertTrue(reopened.folders.isEmpty)
  }

  /// The server counts a name's length in Unicode scalars (Go runes) and refuses more than 200, and a refused folder push is re-sent on every sync. A name of
  /// 150 "é" typed as e + combining accent is 150 characters but 300 scalars: the library must cut it to what the server takes.
  func testANameIsCutToWhatTheServerAccepts() throws {
    let decomposed = String(repeating: "e\u{0301}", count: 150)
    let folder = try library.createFolder(name: decomposed)
    XCTAssertLessThanOrEqual(folder.name.unicodeScalars.count, NotebookLibrary.maxFolderNameLength)
    XCTAssertFalse(folder.name.isEmpty)
  }

  func testFoldersCaughtInALoopShowAtTheTopInsteadOfVanishing() throws {
    let x = try library.createFolder(name: "X")
    let y = try library.createFolder(name: "Y")
    let note = try make("inside", in: x.id)
    library.updateFolder(x.id) { $0.parentID = y.id }
    library.updateFolder(y.id) { $0.parentID = x.id }
    XCTAssertEqual(Set(library.listing(in: nil).folders.map { $0.name }), ["X", "Y"])
    XCTAssertEqual(library.listing(in: x.id).notebooks.map { $0.id }, [note.id])
  }

  func testAFolderThatIsNotThereShowsItsNotebooksAtTheTop() throws {
    let gone = try library.createFolder(name: "gone")
    let note = try make("orphan", in: gone.id)
    library.purgeFolder(gone.id)
    XCTAssertEqual(library.listing(in: nil).notebooks.map { $0.id }, [note.id])
  }
}

/// Folders through the sync: two devices, offline work, conflicts, and a server that does not know folders.
final class FolderSyncTests: XCTestCase {
  var server: FakeInkServer!
  var a: Device!
  var b: Device!

  override func setUpWithError() throws {
    server = FakeInkServer()
    let clock = TestClock()
    a = try Device(server: server, clock: clock)
    b = try Device(server: server, clock: clock)
  }

  func testATreeAndAMovedNotebookReachTheOtherDevice() async throws {
    let math = try a.library.createFolder(name: "math117")
    let sets = try a.library.createFolder(name: "Problem Sets", in: math.id)
    let note = try a.library.create(title: "Set 8", template: .gridDark, in: sets.id)
    try await a.sync()
    XCTAssertEqual(a.library.folder(sets.id)?.sync.dirty, false)
    XCTAssertEqual(server.folders.count, 2)

    try await b.sync()
    XCTAssertEqual(b.library.folders.map { $0.name }.sorted(), ["Problem Sets", "math117"])
    XCTAssertEqual(b.library.folder(sets.id)?.parentID, math.id)
    XCTAssertEqual(b.library.record(note.id)?.folderID, sets.id)
    XCTAssertEqual(b.library.pathText(to: sets.id), "math117 / Problem Sets")

    // B moves the notebook to the top and renames a folder; nothing is downloaded again for a move.
    b.clock.tick(30)
    try b.library.moveNotebook(note.id, to: nil)
    try b.library.renameFolder(sets.id, to: "Sets")
    server.requests.removeAll()
    try await b.sync()
    try await a.sync()
    XCTAssertNil(a.library.record(note.id)?.folderID)
    XCTAssertEqual(a.library.folder(sets.id)?.name, "Sets")
    XCTAssertTrue(a.library.listing(in: nil).notebooks.contains { $0.id == note.id })
    XCTAssertEqual(server.requests.filter { $0.httpMethod == "GET" && $0.url!.path.contains("/blobs/") }.count, 0, "a move is metadata: no file is fetched")
  }

  func testWorkOfflineThenSyncIsCorrect() async throws {
    server.offline = true
    let f = try a.library.createFolder(name: "Offline")
    let sub = try a.library.createFolder(name: "Inner", in: f.id)
    let note = try a.library.create(title: "n", template: .gridDark, in: sub.id)
    try a.library.renameFolder(sub.id, to: "Inner 2")
    do { try await a.sync(); XCTFail("offline") } catch {}
    XCTAssertTrue(a.library.hasUnsynced)
    server.offline = false
    try await a.sync()
    XCTAssertFalse(a.library.hasUnsynced)
    XCTAssertEqual(server.folders[sub.id.uuidString.lowercased()]?.folder.name, "Inner 2")
    XCTAssertEqual(server.rows[note.id.uuidString.lowercased()]?.notebook.folderId, sub.id.uuidString.lowercased())
    try await b.sync()
    XCTAssertEqual(b.library.record(note.id)?.folderID, sub.id)
  }

  func testTheLaterRenameWinsOnFoldersToo() async throws {
    let f = try a.library.createFolder(name: "Start")
    try await a.sync()
    try await b.sync()
    a.clock.tick(10)
    try a.library.renameFolder(f.id, to: "From A")
    b.clock.tick(40)
    try b.library.renameFolder(f.id, to: "From B")
    try await a.sync()
    try await b.sync()
    try await a.sync()
    XCTAssertEqual(a.library.folder(f.id)?.name, "From B")
    XCTAssertEqual(b.library.folder(f.id)?.name, "From B")
  }

  func testTwoDevicesCreatingTheSameNameEndWithTwoFoldersAndOneNamedWithASuffix() async throws {
    let fa = try a.library.createFolder(name: "Notes")
    let fb = try b.library.createFolder(name: "notes")
    try await a.sync()
    try await b.sync()
    try await a.sync()
    XCTAssertEqual(Set(a.library.folders.map { $0.name }), ["Notes", "notes 2"])
    XCTAssertEqual(b.library.folder(fb.id)?.name, "notes 2")
    XCTAssertEqual(a.library.folder(fa.id)?.name, "Notes")
  }

  func testDeletingAFolderOnOneDeviceMovesTheContentsOnTheOther() async throws {
    let f = try a.library.createFolder(name: "Gone soon")
    let note = try a.library.create(title: "kept", template: .gridDark, in: f.id)
    try await a.sync()
    try await b.sync()
    b.clock.tick(30)
    b.library.deleteFolder(f.id)
    try await b.sync()
    try await a.sync()
    XCTAssertNil(a.library.folderOf(f.id))
    XCTAssertNil(a.library.record(note.id)?.folderID, "the notebook is at the top, not deleted")
    XCTAssertNotNil(a.library.record(note.id))
    XCTAssertTrue(a.library.allFolders.isEmpty, "the tombstone is forgotten")
  }

  func testDeletingAFolderWithItsContentsDeletesThemOnTheOtherDevice() async throws {
    let f = try a.library.createFolder(name: "All of it")
    let inner = try a.library.createFolder(name: "inner", in: f.id)
    let note = try a.library.create(title: "inside", template: .gridDark, in: inner.id)
    try await a.sync()
    try await b.sync()
    b.clock.tick(30)
    b.library.deleteFolder(f.id, contents: true)
    try await b.sync()
    try await a.sync()
    XCTAssertNil(a.library.record(note.id))
    XCTAssertTrue(a.library.folders.isEmpty)
  }

  func testPushingTheSameTreeAgainSpendsNoRevision() async throws {
    let f = try a.library.createFolder(name: "Once")
    try await a.sync()
    let revision = server.revision
    a.library.updateFolder(f.id) { $0.sync.dirty = true; $0.sync.serverRevision = 0 }
    try await a.sync()
    XCTAssertEqual(server.revision, revision, "the server already has this very folder")
    XCTAssertFalse(a.library.hasUnsynced)
  }

  func testAServerFromBeforeFoldersKeepsWorkingAndTheFoldersStayLocal() async throws {
    let f = try a.library.createFolder(name: "Local")
    let note = try a.library.create(title: "n", template: .gridDark, in: f.id)
    server.legacy = true
    try await a.sync()
    XCTAssertEqual(a.library.record(note.id)?.folderID, f.id)
    XCTAssertFalse(a.library.record(note.id)!.sync.dirty, "the notebook is synced and stays in its folder here")
    XCTAssertNil(server.rows[note.id.uuidString.lowercased()]?.notebook.folderId)
    XCTAssertTrue(server.folders.isEmpty)
  }

  func testTheWireCarriesTheFolderEvenWhenItIsNullAndOldAnswersDecode() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let top = WireNotebook(id: "x", title: "t", createdAt: now, editedAt: now)
    let json = String(decoding: try WireDates.encoder().encode(top), as: UTF8.self)
    XCTAssertTrue(json.contains("\"folderId\":null"), "an absent key would mean 'leave the folder alone'")
    let folder = String(decoding: try WireDates.encoder().encode(WireFolder(id: "f", name: "n", createdAt: now, editedAt: now)), as: UTF8.self)
    XCTAssertTrue(folder.contains("\"parentId\":null"))
    let before = #"{"data":{"notebooks":[],"deleted":[],"revision":4}}"#
    let pull = try WireDates.decoder().decode(WireEnvelope<WirePullResponse>.self, from: Data(before.utf8)).data
    XCTAssertEqual(pull.folders, [])
    XCTAssertEqual(pull.revision, 4)
    let push = try WireDates.decoder().decode(WireEnvelope<WirePushResponse>.self, from: Data(#"{"data":{"results":[]}}"#.utf8)).data
    XCTAssertEqual(push.folderResults, [])
  }

  /// A deletes folder F (inside P) while B, offline, moves a notebook into F. The notebook must end in P, where the server puts what was in F, not at the top.
  func testANotebookMovedIntoAFolderAnotherDeviceDeletedEndsInItsParent() async throws {
    let p = try a.library.createFolder(name: "P")
    let f = try a.library.createFolder(name: "F", in: p.id)
    let note = try a.library.create(title: "loose", template: .gridDark)
    try await a.sync()
    try await b.sync()
    a.clock.tick(10)
    a.library.deleteFolder(f.id)
    b.clock.tick(30)
    try b.library.moveNotebook(note.id, to: f.id)
    try await a.sync()
    try await b.sync()
    try await a.sync()
    XCTAssertEqual(b.library.folderID(of: b.library.record(note.id)!), p.id, "B: in P")
    XCTAssertEqual(server.rows[note.id.uuidString.lowercased()]?.notebook.folderId, p.id.uuidString.lowercased(), "the server: in P")
    XCTAssertEqual(a.library.folderID(of: a.library.record(note.id)!), p.id, "A: in P")
  }
}
