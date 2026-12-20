import XCTest
import InkCore
import InkLibrary
@testable import InkImport

final class HnoteImporterTests: XCTestCase {
  var root: URL!
  var library: NotebookLibrary!

  override func setUpWithError() throws {
    root = tempDirectory("importer")
    library = try NotebookLibrary(root: root)
  }

  override func tearDown() { try? FileManager.default.removeItem(at: root) }

  /// Three notebooks the way ravenh stores them: a paged one with two pages, a bookmarked one with a picture, an infinite one.
  func seed() -> (FakeHnoteSource, [String]) {
    let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased(), c = UUID().uuidString.lowercased()
    let pa1 = UUID().uuidString.lowercased(), pa2 = UUID().uuidString.lowercased(), pb = UUID().uuidString.lowercased(), pc = UUID().uuidString.lowercased()
    let source = FakeHnoteSource(hnotes: [
      HnoteDTO(id: a, title: "Maths", isPinned: false, layout: "pages", createdAt: t0, updatedAt: t0.addingTimeInterval(100),
               pages: [page(pa2, position: 1, template: "grid"), page(pa1, position: 0, preview: true, template: "dark")]),
      HnoteDTO(id: b, title: "  ", isPinned: true, layout: "pages", createdAt: t0.addingTimeInterval(5), updatedAt: t0.addingTimeInterval(50),
               pages: [page(pb, images: [image("img1")])]),
      HnoteDTO(id: c, title: "Canvas", isPinned: false, layout: "infinite", createdAt: t0.addingTimeInterval(9), updatedAt: t0.addingTimeInterval(60), pages: [page(pc, template: "grid-dark")]),
    ])
    source.put(.drawing(hnote: a, page: pa1), PKFixtures.data(PKFixtures.dense(count: 30)))
    source.put(.preview(hnote: a, page: pa1), makePNG(width: 1640, height: 2122))
    source.put(.drawing(hnote: a, page: pa2), PKFixtures.data([PKFixtures.stroke(PKFixtures.circle(cx: 300, cy: 300, r: 60))]))
    source.put(.drawing(hnote: b, page: pb), PKFixtures.data(PKFixtures.dense(count: 5)))
    source.put(.image(hnote: b, page: pb, image: "img1"), makePNG(width: 120, height: 80))
    source.put(.drawing(hnote: c, page: pc), PKFixtures.data([PKFixtures.stroke(PKFixtures.line(from: -900, to: 2400, y: 1800)), PKFixtures.stroke(PKFixtures.line(from: 0, to: 200, y: 0))]))
    return (source, [a, b, c])
  }

  func importer(_ source: HnoteSource, retries: Int = 3) throws -> HnoteImporter {
    try HnoteImporter(source: source, library: library, decoder: PencilKitDrawingDecoder(), retries: retries, backoff: { _ in })
  }

  final class Recorder: HnoteImportObserver {
    var events: [String] = []
    func importDidPlan(notebooks: Int) { events.append("plan \(notebooks)") }
    func importDidStart(notebook index: Int, of total: Int, title: String, pages: Int) { events.append("start \(index + 1)/\(total) \(title) \(pages)") }
    func importDidFinish(page: Int, of total: Int) { events.append("page \(page)/\(total)") }
    func importDidFinish(notebook item: ImportItem) { events.append("done \(item.title)") }
    func importDidFinish(summary: ImportSummary) { events.append("summary \(summary.items.count)") }
  }

  // MARK: What is imported

  func testEveryNotebookBecomesANotebookWithItsTitleDatesBookmarkAndOrder() async throws {
    let (source, ids) = seed()
    let summary = try await importer(source).run()
    XCTAssertEqual(summary.imported.count, 3)
    XCTAssertNil(summary.stopped)
    let a = try XCTUnwrap(library.record(UUID(uuidString: ids[0])!))
    XCTAssertEqual(a.title, "Maths")
    XCTAssertEqual(a.pageCount, 2)
    XCTAssertEqual(a.createdAt, t0)
    XCTAssertEqual(a.editedAt, t0.addingTimeInterval(100))
    XCTAssertFalse(a.bookmarked)
    XCTAssertTrue(a.sync.dirty, "the sync will send it once the server has inknotes")
    let b = try XCTUnwrap(library.record(UUID(uuidString: ids[1])!))
    XCTAssertTrue(b.bookmarked)
    XCTAssertEqual(b.title, "Untitled")
    XCTAssertEqual(library.records.count, 3)
  }

  func testTheStrokesAndPagesInThePackageMatchWhatWasSeeded() async throws {
    let (source, ids) = seed()
    _ = try await importer(source).run()
    let a = try NotebookStorage.readAll(at: library.packageURL(UUID(uuidString: ids[0])!))
    XCTAssertEqual(a.pages.count, 2)
    XCTAssertEqual(a.pages[0].background.template, .blankDark, "position 0 is the first page: ordered by position")
    XCTAssertEqual(a.pages[1].background.template, .gridLight)
    XCTAssertEqual(a.strokes[a.pages[0].id]?.count, 30)
    XCTAssertEqual(a.strokes[a.pages[1].id]?.count, 1)
    let b = try NotebookStorage.readAll(at: library.packageURL(UUID(uuidString: ids[1])!))
    XCTAssertEqual(b.images.values.reduce(0) { $0 + $1.count }, 1)
    let c = try NotebookStorage.readAll(at: library.packageURL(UUID(uuidString: ids[2])!))
    XCTAssertEqual(c.pages.count, 1)
    XCTAssertEqual(c.strokes.values.reduce(0) { $0 + $1.count }, 2)
  }

  func testTheNotebookIdIsTheHnoteId() async throws {
    let (source, ids) = seed()
    _ = try await importer(source).run()
    XCTAssertEqual(Set(library.records.map { $0.id.uuidString.lowercased() }), Set(ids))
    XCTAssertEqual(HnoteImporter.notebookID(for: "not-a-uuid"), HnoteImporter.notebookID(for: "not-a-uuid"))
    XCTAssertNotEqual(HnoteImporter.notebookID(for: "x"), HnoteImporter.notebookID(for: "y"))
  }

  func testProgressIsReportedInOrder() async throws {
    let (source, _) = seed()
    let imp = try importer(source)
    let recorder = Recorder()
    imp.observers.add(recorder)
    _ = await imp.run()
    XCTAssertEqual(recorder.events.first, "plan 3")
    XCTAssertEqual(recorder.events.last, "summary 3")
    XCTAssertTrue(recorder.events.contains("start 1/3 Maths 2"))
    XCTAssertTrue(recorder.events.contains("page 2/2"))
    XCTAssertLessThan(recorder.events.firstIndex(of: "start 1/3 Maths 2")!, recorder.events.firstIndex(of: "done Maths")!)
  }

  // MARK: Idempotent, resumable

  func testARerunChangesNothing() async throws {
    let (source, _) = seed()
    let imp = try importer(source)
    _ = await imp.run()
    let before = library.records
    let second = await imp.run()
    XCTAssertEqual(second.imported.count, 0)
    XCTAssertEqual(second.items.map { $0.outcome }, [.alreadyImported, .alreadyImported, .alreadyImported])
    XCTAssertEqual(library.records, before)
    // a fresh importer on the same library (the app was restarted) agrees
    let third = await (try importer(source)).run()
    XCTAssertEqual(third.imported.count, 0)
    XCTAssertEqual(library.records.count, 3)
  }

  func testALostLedgerStillDoesNotDuplicate() async throws {
    let (source, _) = seed()
    _ = await (try importer(source)).run()
    try FileManager.default.removeItem(at: root.appendingPathComponent(ImportLedger.fileName))
    let again = await (try importer(source)).run()
    XCTAssertEqual(again.imported.count, 0)
    XCTAssertEqual(library.records.count, 3)
    XCTAssertEqual(try ImportLedger(directory: root).entries.count, 3, "the ledger is rebuilt from the library")
  }

  func testAFailureStopsNothingButTheNotebookAndTheNextRunFinishesIt() async throws {
    let (source, ids) = seed()
    var broken = true
    source.failBlob = { blob in
      if broken, case .drawing(let h, _) = blob, h == ids[1] { return ApiFailure.http(500, "") }
      return nil
    }
    let first = await (try importer(source)).run()
    XCTAssertEqual(first.imported.count, 2)
    XCTAssertEqual(first.failed.count, 1)
    XCTAssertEqual(library.records.count, 2)
    XCTAssertNil(library.record(UUID(uuidString: ids[1])!), "a failed notebook leaves nothing behind")
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("import-staging/\(UUID(uuidString: ids[1])!.uuidString)").path))
    broken = false
    let second = await (try importer(source)).run()
    XCTAssertEqual(second.imported.count, 1)
    XCTAssertEqual(second.items.filter { $0.outcome == .alreadyImported }.count, 2)
    XCTAssertEqual(library.records.count, 3)
  }

  func testAConnectionThatDropsOnceIsRetried() async throws {
    let (source, _) = seed()
    var failures = 2
    source.failBlob = { _ in
      if failures > 0 { failures -= 1; return ApiFailure.offline("dropped") }
      return nil
    }
    let summary = await (try importer(source)).run()
    XCTAssertEqual(summary.imported.count, 3)
  }

  func testAnUnauthorizedTokenStopsTheWholeRun() async throws {
    let (source, _) = seed()
    source.failBlob = { _ in ApiFailure.unauthorized }
    let summary = await (try importer(source)).run()
    XCTAssertEqual(summary.stopped, "api token rejected")
    XCTAssertEqual(summary.items.count, 1, "the rest is left for the next run")
    XCTAssertEqual(library.records.count, 0)
  }

  func testNoConnectionToTheSnapshotStopsWithAReason() async throws {
    let source = FakeHnoteSource()
    source.snapshotError = ApiFailure.offline("no route")
    let summary = await (try importer(source)).run()
    XCTAssertEqual(summary.stopped, "\(SyncText.unreachable) (no route)")
    XCTAssertEqual(summary.items.count, 0)
  }

  func testCancelStopsAfterTheNotebookInHand() async throws {
    let (source, _) = seed()
    let imp = try importer(source)
    final class Canceller: HnoteImportObserver { let importer: HnoteImporter; init(_ i: HnoteImporter) { importer = i }; func importDidFinish(notebook item: ImportItem) { importer.cancel() } }
    let canceller = Canceller(imp)
    imp.observers.add(canceller)
    let summary = await imp.run()
    XCTAssertEqual(summary.stopped, "cancelled")
    XCTAssertEqual(summary.imported.count, 1)
    imp.observers.remove(canceller)
    let rest = await imp.run()
    XCTAssertEqual(rest.imported.count, 2)
    XCTAssertEqual(library.records.count, 3)
  }

  func testAKillBetweenAdoptionAndTheLedgerIsRepaired() async throws {
    let (source, ids) = seed()
    _ = await (try importer(source)).run()
    // as if the app died after the library took the notebook but before the ledger line: drop the line
    try FileManager.default.removeItem(at: root.appendingPathComponent(ImportLedger.fileName))
    let again = try importer(source)
    let summary = await again.run()
    XCTAssertEqual(summary.imported.count, 0)
    XCTAssertEqual(again.ledgerEntries.map { $0.hnoteID }.sorted(), ids.sorted())
  }

  // MARK: Changed since, removed since, copies

  func testAnHnoteChangedAfterTheImportIsLeftAlone() async throws {
    let (source, ids) = seed()
    let imp = try importer(source)
    _ = await imp.run()
    library.rename(UUID(uuidString: ids[0])!, to: "Edited in ravenink")
    source.hnotes[0].updatedAt = t0.addingTimeInterval(9999)
    let summary = await imp.run()
    XCTAssertEqual(summary.items[0].outcome, .changedSinceImport)
    XCTAssertEqual(library.record(UUID(uuidString: ids[0])!)?.title, "Edited in ravenink")
  }

  func testAnImportedNotebookThatWasDeletedIsNotBroughtBack() async throws {
    let (source, ids) = seed()
    let imp = try importer(source)
    _ = await imp.run()
    library.purge(UUID(uuidString: ids[2])!)
    let summary = await imp.run()
    XCTAssertEqual(summary.items[2].outcome, .removedSinceImport)
    XCTAssertNil(library.record(UUID(uuidString: ids[2])!))
  }

  struct FakeLookup: InkNotebookLookup {
    var live: Set<UUID> = []
    var deleted: Set<UUID> = []
    var error: Error?
    func serverNotebooks() async throws -> (live: Set<UUID>, deleted: Set<UUID>) {
      if let error { throw error }
      return (live, deleted)
    }
  }

  func testANotebookTheServerAlreadyHasIsNotImportedAgainOnAnotherDevice() async throws {
    // A second device (or a reinstall) that has not pulled yet: importing again would push the same id with base 0, lose to the server's row and leave a
    // "(conflict copy)" of every notebook; one deleted elsewhere would come back.
    let (source, ids) = seed()
    let lookup = FakeLookup(live: [UUID(uuidString: ids[0])!], deleted: [UUID(uuidString: ids[1])!])
    let imp = try HnoteImporter(source: source, lookup: lookup, library: library, decoder: PencilKitDrawingDecoder(), backoff: { _ in })
    let summary = await imp.run()
    XCTAssertEqual(summary.items.map { $0.outcome }, [.onServer, .removedSinceImport, .imported(partial: false)])
    XCTAssertNil(library.record(UUID(uuidString: ids[0])!))
    XCTAssertNil(library.record(UUID(uuidString: ids[1])!))
    XCTAssertNotNil(library.record(UUID(uuidString: ids[2])!))
    XCTAssertFalse(source.requested.contains { $0.contains(ids[0]) || $0.contains(ids[1]) }, "nothing of a notebook the server has is fetched")
  }

  func testAServerWithoutInkNotebooksIsNoReasonToStopAndAnOfflineOneIs() async throws {
    let (source, _) = seed()
    let older = try HnoteImporter(source: source, lookup: FakeLookup(error: ApiFailure.serverLacksInkNotebooks), library: library, decoder: PencilKitDrawingDecoder(), backoff: { _ in })
    let first = await older.run()
    XCTAssertEqual(first.imported.count, 3)
    try? FileManager.default.removeItem(at: root)
    library = try NotebookLibrary(root: tempDirectory("importer-offline"))
    let offline = try HnoteImporter(source: source, lookup: FakeLookup(error: ApiFailure.offline("no route")), library: library, decoder: PencilKitDrawingDecoder(), backoff: { _ in })
    let second = await offline.run()
    XCTAssertNotNil(second.stopped)
    XCTAssertTrue(second.items.isEmpty)
    XCTAssertTrue(library.records.isEmpty)
  }

  func testImportAgainAsACopyMakesANewNotebook() async throws {
    let (source, ids) = seed()
    let imp = try importer(source)
    _ = await imp.run()
    let item = await imp.importAgainAsCopy(hnoteID: ids[0])
    XCTAssertEqual(item?.outcome, .imported(partial: false))
    XCTAssertEqual(library.records.count, 4)
    XCTAssertTrue(library.records.contains { $0.title == "Maths (imported again)" })
    XCTAssertNotNil(library.record(UUID(uuidString: ids[0])!))
  }

  // MARK: Damage

  func testACorruptDrawingImportsAnEmptyPageAndKeepsTheFile() async throws {
    let (source, ids) = seed()
    let pa1 = source.hnotes[0].pages.first { $0.position == 0 }!.id
    source.put(.drawing(hnote: ids[0], page: pa1), Data("garbage".utf8))
    let summary = await (try importer(source)).run()
    let item = summary.items[0]
    XCTAssertEqual(item.outcome, .imported(partial: true))
    XCTAssertFalse(item.warnings.isEmpty)
    let package = library.packageURL(UUID(uuidString: ids[0])!)
    XCTAssertTrue(FileManager.default.fileExists(atPath: package.appendingPathComponent("import-failed/\(pa1).drawing").path))
    XCTAssertEqual(try ImportLedger(directory: root).entry(for: ids[0])?.status, .partial)
  }

  func testAMissingPictureIsAWarning() async throws {
    let (source, ids) = seed()
    source.blobs.removeValue(forKey: HnoteBlob.image(hnote: ids[1], page: source.hnotes[1].pages[0].id, image: "img1").path)
    let summary = await (try importer(source)).run()
    XCTAssertEqual(summary.items[1].outcome, .imported(partial: true))
    XCTAssertEqual(summary.items[1].counts.images, 0)
  }

  // MARK: Read only

  func testTheImporterOnlyEverReads() async throws {
    let (source, _) = seed()
    _ = await (try importer(source)).run()
    XCTAssertTrue(source.requested.allSatisfy { $0.hasPrefix("api/hnotes/") })
    XCTAssertFalse(source.requested.isEmpty)
  }

  func testTheLedgerExplainsEachNotebook() async throws {
    let (source, ids) = seed()
    _ = await (try importer(source)).run()
    let entry = try XCTUnwrap(try ImportLedger(directory: root).entry(for: ids[0]))
    XCTAssertEqual(entry.counts.strokes, 31)
    XCTAssertEqual(entry.counts.pages, 2)
    XCTAssertEqual(entry.widthSource, .preview)
    XCTAssertEqual(entry.naturalWidth, 820)
    XCTAssertEqual(entry.notebookID, UUID(uuidString: ids[0]))
  }

  func testAnUnreadableLedgerIsAnErrorNotAnEmptyOne() throws {
    try Data("{nope".utf8).write(to: root.appendingPathComponent(ImportLedger.fileName))
    XCTAssertThrowsError(try ImportLedger(directory: root))
  }
}
