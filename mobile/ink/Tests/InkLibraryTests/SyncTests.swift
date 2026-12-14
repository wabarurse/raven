import XCTest
import InkCore
@testable import InkLibrary

/// The sync of two devices through the protocol of backend/internal/inknotes (the fake server applies the same rules as the Go service).
final class SyncTests: XCTestCase {
  var server: FakeInkServer!
  var a: Device!
  var b: Device!

  override func setUpWithError() throws {
    server = FakeInkServer()
    let clock = TestClock()
    a = try Device(server: server, clock: clock)
    b = try Device(server: server, clock: clock)
  }

  /// A notebook on A with one stroke, pushed.
  func publish(_ title: String = "Maths") async throws -> NotebookRecord {
    let record = try a.library.create(title: title, template: .gridDark)
    try writeStroke(into: a.library.packageURL(record.id))
    a.clock.tick()
    a.library.noteSaved(record.id, summary: NotebookSummary(pages: try NotebookStorage.readAll(at: a.library.packageURL(record.id)).pages))
    try await a.sync()
    return a.library.record(record.id)!
  }

  func testTheCoverGoesUpOnceAndTheRowSaysSo() async throws {
    a.coverPNG = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    let made = try await publish("Covered")
    XCTAssertEqual(server.rows[made.id.uuidString.lowercased()]?.notebook.hasCover, true)
    let key = "\(made.id.uuidString.lowercased())/blobs/cover"
    XCTAssertEqual(server.blobs[key], a.coverPNG)
    let puts = server.puts.filter { $0.hasSuffix("/blobs/cover") }.count
    XCTAssertEqual(puts, 1)
    // an edit with the same cover sends no cover again; a new cover replaces it
    a.clock.tick()
    a.library.rename(made.id, to: "Covered 2")
    try await a.sync()
    XCTAssertEqual(server.puts.filter { $0.hasSuffix("/blobs/cover") }.count, 1)
    a.coverPNG = Data([0x89, 0x50, 0x4E, 0x47, 9, 9])
    a.clock.tick()
    a.library.rename(made.id, to: "Covered 3")
    try await a.sync()
    XCTAssertEqual(server.blobs[key], a.coverPNG)
  }

  func testANotebookWithoutADrawnCoverSaysSoAndTheCoverFollowsOnTheNextPush() async throws {
    let made = try await publish("Plain")
    XCTAssertEqual(server.rows[made.id.uuidString.lowercased()]?.notebook.hasCover, false)
    a.coverPNG = Data([0x89, 0x50, 0x4E, 0x47, 5])
    a.library.coverDrawn(made.id)
    XCTAssertTrue(a.library.record(made.id)!.sync.dirty, "a cover drawn for a synced notebook is a thing to send")
    try await a.sync()
    XCTAssertEqual(server.rows[made.id.uuidString.lowercased()]?.notebook.hasCover, true)
  }

  func testANotebookCreatedOnOneDeviceArrivesOnTheOtherWithItsInk() async throws {
    let made = try await publish()
    XCTAssertFalse(made.sync.dirty)
    XCTAssertEqual(made.sync.serverRevision, 1)
    let report = try await b.sync()
    XCTAssertEqual(report.pulled, 1)
    let got = try XCTUnwrap(b.library.record(made.id))
    XCTAssertEqual(got.title, "Maths")
    XCTAssertFalse(got.sync.dirty)
    XCTAssertEqual(got.sync.serverRevision, 1)
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(made.id)), 1)
    XCTAssertEqual(try NotebookStorage.readAll(at: b.library.packageURL(made.id)).pages, try NotebookStorage.readAll(at: a.library.packageURL(made.id)).pages)
    // Nothing more to do on either side: the next syncs send and take nothing.
    let putsBefore = server.puts.count
    let again = try await b.sync()
    XCTAssertEqual(again.pulled + again.pushed, 0)
    let theirs = try await a.sync()
    XCTAssertEqual(theirs.pulled + theirs.pushed, 0)
    XCTAssertEqual(server.puts.count, putsBefore)
  }

  /// Pages moved into a notebook on B (its package written, the library told) while B was downloading the other device's newer version: the download must
  /// not replace the package under them. Before the fix the moved pages were gone from B (and the notebook they left had already dropped them).
  func testAWriteDuringADownloadIsNeverReplacedByIt() async throws {
    let made = try await publish()
    try await b.sync()
    // A edits (a new version on the server); B downloads it, and in the middle of the download a page arrives on B's copy.
    a.clock.tick()
    try writeStroke(into: a.library.packageURL(made.id), seed: 2)
    a.library.noteSaved(made.id, summary: NotebookSummary(pages: try NotebookStorage.readAll(at: a.library.packageURL(made.id)).pages))
    try await a.sync()
    var wrote = false
    server.onBlobGet = { [b] _ in
      guard !wrote, let b else { return }
      wrote = true
      b.clock.tick(5)
      try? writeStroke(into: b.library.packageURL(made.id), seed: 9)
      b.library.noteSaved(made.id, summary: NotebookSummary(pageCount: 1, coverTone: .dark, hasPDF: false))
    }
    let first = try await b.sync()
    server.onBlobGet = nil
    XCTAssertTrue(wrote, "a blob was downloaded")
    XCTAssertGreaterThanOrEqual(first.deferred, 1, "the download was dropped, not applied")
    XCTAssertTrue(try NotebookStorage.readAll(at: b.library.packageURL(made.id)).strokes.values.joined().contains { $0.color == InkColor(hex: UInt32(0x102030 + 9)) },
                  "B's own write is still there")
    // The next syncs settle it: B's later edit wins, A's version is kept as a copy; nothing is lost.
    try await b.sync()
    try await a.sync()
    try await b.sync()
    XCTAssertTrue(try NotebookStorage.readAll(at: b.library.packageURL(made.id)).strokes.values.joined().contains { $0.color == InkColor(hex: UInt32(0x102030 + 9)) })
  }

  func testEveryRequestCarriesTheBearerToken() async throws {
    _ = try await publish()
    XCTAssertFalse(server.requests.isEmpty)
    for request in server.requests { XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret", "\(request.url!.path)") }
  }

  func testOnlyChangedFilesGoUp() async throws {
    let made = try await publish()
    let firstPuts = server.puts.count
    XCTAssertGreaterThanOrEqual(firstPuts, 2, "the manifest and the page with ink")
    // A rename touches no file: only the metadata is pushed.
    a.clock.tick()
    a.library.rename(made.id, to: "Maths II")
    try await a.sync()
    XCTAssertEqual(server.puts.count, firstPuts)
    // More ink changes the page file and nothing else of the pages.
    try writeStroke(into: a.library.packageURL(made.id), seed: 2)
    a.clock.tick()
    a.library.noteSaved(made.id, summary: NotebookSummary(pageCount: 1, coverTone: .dark, hasPDF: false))
    try await a.sync()
    XCTAssertEqual(server.puts.count - firstPuts, 2, "the manifest and the one page")
    let report = try await b.sync()
    XCTAssertEqual(report.pulled, 1)
    XCTAssertEqual(b.library.record(made.id)?.title, "Maths II")
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(made.id)), 2)
  }

  func testRenameBookmarkAndDeleteTravel() async throws {
    let made = try await publish()
    try await b.sync()
    b.clock.tick()
    b.library.setBookmarked(made.id, true)
    try await b.sync()
    try await a.sync()
    XCTAssertEqual(a.library.record(made.id)?.bookmarked, true)
    a.clock.tick(); a.clock.tick()
    a.library.delete(made.id)
    try await a.sync()
    XCTAssertNil(a.library.record(made.id), "the tombstone is gone once the server has it")
    let report = try await b.sync()
    XCTAssertEqual(report.removed, 1)
    XCTAssertNil(b.library.record(made.id))
    XCTAssertFalse(FileManager.default.fileExists(atPath: b.library.packageURL(made.id).path))
  }

  // MARK: Conflicts

  func testTheLaterEditWinsAndTheOtherIsKeptAsACopy() async throws {
    let made = try await publish()
    try await b.sync()
    // Both edit from the same base (ink and title); B edits last.
    a.clock.tick()
    a.library.rename(made.id, to: "A's title")
    try writeStroke(into: a.library.packageURL(made.id), seed: 3)
    a.library.noteSaved(made.id, summary: NotebookSummary(pageCount: 1, coverTone: .dark, hasPDF: false))
    b.clock.time = a.clock.time.addingTimeInterval(30)
    b.library.rename(made.id, to: "B's title")
    try await a.sync()      // A pushes first and is applied (its base is current)
    let report = try await b.sync()
    XCTAssertEqual(report.notices.map { $0.kind }, [.keptThisDevice], "B's edit is later: it keeps it")
    XCTAssertTrue(report.notices[0].message.contains("kept as a copy"))
    XCTAssertEqual(b.library.record(made.id)?.title, "B's title")
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(made.id)), 1, "B's version")
    // A's version is not thrown away: B keeps it as a copy and sends it up.
    let copy = try XCTUnwrap(b.library.records.first { $0.title == "A's title (conflict copy)" })
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(copy.id)), 2, "A's ink")
    XCTAssertFalse(b.library.record(copy.id)!.sync.dirty, "pushed in the same run")
    let seen = try await a.sync()
    XCTAssertEqual(a.library.record(made.id)?.title, "B's title")
    XCTAssertGreaterThanOrEqual(seen.pulled, 1)
    XCTAssertEqual(try strokeCount(in: a.library.packageURL(copy.id)), 2, "A gets its own version back as the copy")
  }

  func testAPushThatReplacesAnUnseenVersionKeepsThatVersionAsACopy() async throws {
    // A's edit lands between B's pull and B's push, and B's edit is the later one: the server applies B's and hands back A's.
    let made = try await publish()
    try await b.sync()
    a.clock.tick()
    try writeStroke(into: a.library.packageURL(made.id), seed: 4)
    a.library.noteSaved(made.id, summary: NotebookSummary(pageCount: 1, coverTone: .dark, hasPDF: false))
    try await a.sync()
    b.clock.time = a.clock.time.addingTimeInterval(30)
    b.library.rename(made.id, to: "B later")
    server.hidePullOnce = true
    let report = try await b.sync()
    XCTAssertEqual(report.notices.first?.kind, .keptThisDevice)
    let copy = try XCTUnwrap(b.library.records.first { $0.title.hasSuffix("(conflict copy)") })
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(copy.id)), 2, "A's version, kept")
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(made.id)), 1)
  }

  func testAnEarlierEditLosesToTheServerAndIsKeptAsAConflictCopy() async throws {
    let made = try await publish()
    try await b.sync()
    b.clock.tick()
    b.library.rename(made.id, to: "B early")
    try writeStroke(into: b.library.packageURL(made.id), seed: 5)
    b.library.noteSaved(made.id, summary: NotebookSummary(pageCount: 1, coverTone: .dark, hasPDF: false))
    // A edits later (and gets there first).
    a.clock.time = b.clock.time.addingTimeInterval(60)
    a.library.rename(made.id, to: "A late")
    try await a.sync()
    let report = try await b.sync()
    let notice = try XCTUnwrap(report.notices.first)
    XCTAssertEqual(notice.kind, .tookServerKeptCopy)
    XCTAssertTrue(notice.message.contains("kept as a copy"))
    XCTAssertEqual(b.library.record(made.id)?.title, "A late")
    let copy = try XCTUnwrap(b.library.record(try XCTUnwrap(notice.copyID)))
    XCTAssertEqual(copy.title, "B early (conflict copy)")
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(copy.id)), 2, "B's version, with its ink, is intact")
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(made.id)), 1, "the notebook itself is the server's")
    // The copy goes up in the same run and reaches A.
    XCTAssertFalse(b.library.record(copy.id)!.sync.dirty)
    try await a.sync()
    XCTAssertEqual(a.library.records.count, 2)
  }

  func testAPushRejectedForAStaleBaseKeepsACopyToo() async throws {
    // A's edit lands between B's pull and B's push: the server rejects B's (earlier) edit and B takes the server's version.
    let made = try await publish()
    try await b.sync()
    b.clock.tick()
    b.library.rename(made.id, to: "B early")
    a.clock.time = b.clock.time.addingTimeInterval(60)
    a.library.rename(made.id, to: "A late")
    try await a.sync()
    server.hidePullOnce = true
    let report = try await b.sync()
    XCTAssertEqual(report.notices.first?.kind, .tookServerKeptCopy)
    XCTAssertEqual(b.library.record(made.id)?.title, "A late")
    XCTAssertEqual(b.library.records.map { $0.title }.sorted(), ["A late", "B early (conflict copy)"])
    XCTAssertTrue(b.library.records.allSatisfy { !$0.sync.dirty }, "the copy was pushed in the same run")
  }

  func testTheLosersUploadNeverReplacesTheWinnersFilesOnTheServer() async throws {
    // Both devices write ink on the same page; A's later edit lands between B's pull and B's push. B uploads its page before the push is
    // rejected: that upload must not take the place of A's page on the server (B, and any third device, then downloads A's version).
    let made = try await publish()
    try await b.sync()
    b.clock.tick()
    try writeStroke(into: b.library.packageURL(made.id), seed: 5)
    b.library.noteSaved(made.id, summary: NotebookSummary(pageCount: 1, coverTone: .dark, hasPDF: false))
    a.clock.time = b.clock.time.addingTimeInterval(60)
    try writeStroke(into: a.library.packageURL(made.id), seed: 6)
    try writeStroke(into: a.library.packageURL(made.id), seed: 7)
    a.library.noteSaved(made.id, summary: NotebookSummary(pageCount: 1, coverTone: .dark, hasPDF: false))
    try await a.sync()
    server.hidePullOnce = true
    let report = try await b.sync()
    XCTAssertEqual(report.notices.first?.kind, .tookServerKeptCopy)
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(made.id)), 3, "A's version")
    let copy = try XCTUnwrap(b.library.records.first { $0.title.hasSuffix("(conflict copy)") })
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(copy.id)), 2, "B's version, kept")
    let c = try Device(server: server, clock: a.clock)
    try await c.sync()
    XCTAssertEqual(try strokeCount(in: c.library.packageURL(made.id)), 3, "a third device gets A's version")
    XCTAssertEqual(try strokeCount(in: c.library.packageURL(copy.id)), 2)
  }

  func testEditedHereAfterAnotherDeviceDeletedItBringsItBack() async throws {
    let made = try await publish()
    try await b.sync()
    a.clock.tick()
    a.library.delete(made.id)
    try await a.sync()
    b.clock.time = a.clock.time.addingTimeInterval(120)
    b.library.rename(made.id, to: "still here")
    let report = try await b.sync()
    XCTAssertEqual(report.notices.map { $0.kind }, [.keptThisDevice])
    XCTAssertEqual(b.library.record(made.id)?.title, "still here")
    XCTAssertFalse(server.rows[made.uuidLower]!.deleted, "the notebook is live on the server again")
    try await a.sync()
    XCTAssertEqual(a.library.record(made.id)?.title, "still here")
  }

  func testDeletedElsewhereAfterMyEditKeepsMyVersionAsACopy() async throws {
    let made = try await publish()
    try await b.sync()
    b.clock.tick()
    b.library.rename(made.id, to: "edited early")
    a.clock.time = b.clock.time.addingTimeInterval(120)
    a.library.delete(made.id)
    try await a.sync()
    let report = try await b.sync()
    XCTAssertEqual(report.notices.map { $0.kind }, [.deletedElsewhereKeptCopy])
    XCTAssertNil(b.library.record(made.id))
    XCTAssertEqual(b.library.records.map { $0.title }, ["edited early (conflict copy)"])
  }

  func testDeletedHereAfterAnotherDeviceEditedItRestoresIt() async throws {
    let made = try await publish()
    try await b.sync()
    b.clock.tick()
    b.library.rename(made.id, to: "B edit")
    try await b.sync()
    a.clock.time = b.clock.time.addingTimeInterval(-5)   // A deleted before B's edit (by the clocks)
    a.library.delete(made.id)
    let report = try await a.sync()
    XCTAssertEqual(report.notices.map { $0.kind }, [.restoredFromServer])
    XCTAssertEqual(a.library.record(made.id)?.title, "B edit")
    XCTAssertEqual(try strokeCount(in: a.library.packageURL(made.id)), 1)
  }

  func testAnOpenNotebookIsNotReplacedUnderTheOwnerAndIsTakenLater() async throws {
    let made = try await publish()
    try await b.sync()
    a.clock.tick()
    a.library.rename(made.id, to: "A renamed")
    try await a.sync()
    b.busy = [made.id]
    let first = try await b.sync()
    XCTAssertEqual(first.deferred, 1)
    XCTAssertEqual(b.library.record(made.id)?.title, "Maths", "untouched while open")
    XCTAssertEqual(b.library.syncCursor, 1, "the cursor stays behind it")
    b.busy = []
    let second = try await b.sync()
    XCTAssertEqual(second.pulled, 1)
    XCTAssertEqual(b.library.record(made.id)?.title, "A renamed")
  }

  // MARK: Failures

  func testAWrongTokenIsReportedAsRejected() async throws {
    _ = try a.library.create(template: .gridDark)
    server.token = "other"
    do { _ = try await a.sync(); XCTFail("must throw") } catch { XCTAssertEqual(error as? ApiFailure, .unauthorized) }
    XCTAssertTrue(a.library.records[0].sync.dirty, "nothing is lost: it is sent when the token is right")
  }

  func testAServerWithoutTheRoutesIsReportedAsSuch() async throws {
    server.routesExist = false
    do { _ = try await a.sync(); XCTFail("must throw") } catch { XCTAssertEqual(error as? ApiFailure, .serverLacksInkNotebooks) }
  }

  func testOfflineIsReportedAndKeepsEverythingDirty() async throws {
    _ = try a.library.create(template: .gridDark)
    server.offline = true
    do { _ = try await a.sync(); XCTFail("must throw") } catch { guard case .offline? = error as? ApiFailure else { return XCTFail("\(error)") } }
    XCTAssertTrue(a.library.records[0].sync.dirty)
    server.offline = false
    let report = try await a.sync()
    XCTAssertEqual(report.pushed, 1)
  }

  func testAnInterruptedDownloadChangesNothing() async throws {
    let made = try await publish()
    try await b.sync()
    a.clock.tick()
    try writeStroke(into: a.library.packageURL(made.id), seed: 9)
    a.library.noteSaved(made.id, summary: NotebookSummary(pageCount: 1, coverTone: .dark, hasPDF: false))
    try await a.sync()
    // A page's bytes go missing on the server: B's download fails, B's notebook stays as it was.
    for key in server.blobs.keys where key.contains("/blobs/page/") { server.blobs[key] = Data("damaged".utf8) }
    do { _ = try await b.sync(); XCTFail("must throw") } catch { XCTAssertEqual((error as? ApiFailure).map { "\($0)" }?.contains("hash"), true) }
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(made.id)), 1)
    XCTAssertEqual(b.library.syncCursor, 1)
  }
}

extension NotebookRecord { var uuidLower: String { id.uuidString.lowercased() } }

/// A page downloaded from the server is stored under the package's own name (upper case UUID, `NotebookPackage.fileName`), the one the notebook reads: the
/// server's ids are lower case, and on a file system that tells the cases apart (an iPad's) a lower case file was not found, so a notebook synced down showed
/// no ink. The directory listing gives the name as stored even on the Mac's case-insensitive disk.
final class DownloadedPageNameTests: XCTestCase {
  func testADownloadedPageIsStoredUnderThePackagesOwnName() async throws {
    let server = FakeInkServer()
    let clock = TestClock()
    let a = try Device(server: server, clock: clock)
    let b = try Device(server: server, clock: clock)
    let record = try a.library.create(title: "Maths", template: .gridDark)
    try writeStroke(into: a.library.packageURL(record.id))
    a.clock.tick()
    a.library.noteSaved(record.id, summary: NotebookSummary(pages: try NotebookStorage.readAll(at: a.library.packageURL(record.id)).pages))
    try await a.sync()
    let report = try await b.sync()
    XCTAssertEqual(report.pulled, 1)
    let package = b.library.packageURL(record.id)
    let inked = try NotebookStorage.readAll(at: a.library.packageURL(record.id)).strokes.filter { !$0.value.isEmpty }.keys
    XCTAssertFalse(inked.isEmpty)
    let stored = try FileManager.default.contentsOfDirectory(atPath: package.appendingPathComponent(NotebookPackage.pagesDirectory).path)
    XCTAssertEqual(Set(stored), Set(inked.map { NotebookPackage.fileName(for: $0) }), "page files under their canonical names")
  }
}
