import XCTest
import InkCore
@testable import InkLibrary

final class LibraryTests: XCTestCase {
  var clock: TestClock!
  var root: URL!

  override func setUpWithError() throws {
    clock = TestClock()
    root = temporaryDirectory()
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

  func makeLibrary() throws -> NotebookLibrary { try NotebookLibrary(root: root, now: clock.now) }

  func testCreateMakesAPackageWithOnePageOfTheTemplate() throws {
    let library = try makeLibrary()
    let record = try library.create(title: "  Maths ", template: .blankLight)
    XCTAssertEqual(record.title, "Maths")
    XCTAssertEqual(record.pageCount, 1)
    XCTAssertEqual(record.coverTone, .light, "a light template's notebook has a light cover")
    XCTAssertTrue(record.sync.dirty)
    let read = try NotebookStorage.readAll(at: library.packageURL(record.id))
    XCTAssertEqual(read.pages.count, 1)
    XCTAssertEqual(read.pages[0].background, .template(.blankLight))
    let dark = try library.create(template: .gridDark)
    XCTAssertEqual(dark.title, "Untitled")
    XCTAssertEqual(dark.coverTone, .dark)
  }

  func testRecordsAreMostRecentlyEditedFirstAndPersist() throws {
    let library = try makeLibrary()
    let a = try library.create(title: "a", template: .gridDark)
    clock.tick()
    let b = try library.create(title: "b", template: .gridDark)
    XCTAssertEqual(library.records.map { $0.id }, [b.id, a.id])
    clock.tick()
    library.rename(a.id, to: "alpha")
    XCTAssertEqual(library.records.map { $0.title }, ["alpha", "b"])
    library.setBookmarked(b.id, true)
    let reopened = try makeLibrary()
    XCTAssertEqual(reopened.records, library.records, "the index survives a relaunch")
    XCTAssertEqual(reopened.record(b.id)?.bookmarked, true)
  }

  func testSectionsAndSearch() throws {
    let library = try makeLibrary()
    var ids: [UUID] = []
    for title in ["Real Analysis", "Recipes", "Contracts", "Sketchbook"] { clock.tick(); ids.append(try library.create(title: title, template: .gridDark).id) }
    library.setBookmarked(ids[1], true)
    library.noteSaved(ids[2], summary: NotebookSummary(pageCount: 9, coverTone: .light, hasPDF: true))
    XCTAssertEqual(library.records(in: .bookmarked).map { $0.title }, ["Recipes"])
    XCTAssertEqual(library.records(in: .pdfs).map { $0.title }, ["Contracts"])
    XCTAssertEqual(library.records(in: .all, search: "REC").map { $0.title }, ["Recipes"])
    XCTAssertEqual(library.records(in: .all, search: "rÉcipe").map { $0.title }, ["Recipes"], "diacritics are ignored")
    XCTAssertEqual(library.records(in: .all, search: "zzz").count, 0)
    XCTAssertEqual(library.records(in: .all, search: "  ").count, 4, "a blank search shows everything")
    clock.tick()
    library.markOpened(ids[0])
    XCTAssertEqual(library.records(in: .recent).first?.title, "Real Analysis", "opening a notebook brings it to the front of the recent ones")
    XCTAssertEqual(library.records(in: .pdfs).first?.pageCount, 9)
  }

  func testDeleteRemovesAnUnsyncedNotebookAtOnceAndKeepsATombstoneForASyncedOne() throws {
    let library = try makeLibrary()
    let fresh = try library.create(title: "fresh", template: .gridDark)
    library.delete(fresh.id)
    XCTAssertNil(library.record(fresh.id))
    XCTAssertFalse(FileManager.default.fileExists(atPath: library.packageURL(fresh.id).path))

    let synced = try library.create(title: "synced", template: .gridDark)
    library.update(synced.id) { $0.sync.serverRevision = 7; $0.sync.dirty = false }
    clock.tick()
    library.delete(synced.id)
    XCTAssertTrue(library.records.isEmpty, "gone from the screen")
    let tombstone = try XCTUnwrap(library.record(synced.id))
    XCTAssertTrue(tombstone.isDeleted && tombstone.sync.dirty, "waiting for the server to be told")
    XCTAssertFalse(FileManager.default.fileExists(atPath: library.packageURL(synced.id).path))
  }

  func testObserversAreToldOfChanges() throws {
    final class Spy: NotebookLibraryObserver { var count = 0; func libraryDidChange(_ library: NotebookLibrary) { count += 1 } }
    let library = try makeLibrary()
    let spy = Spy()
    library.observers.add(spy)
    let r = try library.create(template: .gridDark)
    library.rename(r.id, to: "x")
    library.delete(r.id)
    XCTAssertEqual(spy.count, 3)
  }

  func testADamagedIndexIsAnErrorNotAFreshLibrary() throws {
    _ = try makeLibrary().create(template: .gridDark)
    try Data("{ not json".utf8).write(to: root.appendingPathComponent(NotebookLibrary.indexName))
    XCTAssertThrowsError(try makeLibrary()) { XCTAssertTrue("\($0)".contains("index")) }
  }

  func testConflictCopyIsANewNotebookWithTheSameContent() throws {
    let library = try makeLibrary()
    let r = try library.create(title: "Notes", template: .gridDark)
    try writeStroke(into: library.packageURL(r.id))
    let copy = try library.makeConflictCopy(of: r.id)
    XCTAssertNotEqual(copy.id, r.id)
    XCTAssertEqual(copy.title, "Notes (conflict copy)")
    XCTAssertEqual(copy.sync.serverRevision, 0)
    XCTAssertEqual(try strokeCount(in: library.packageURL(copy.id)), 1)
  }

  // MARK: The earlier build's single notebook

  func testTheSingleNotebookOfTheEarlierBuildsMovesIntoTheLibraryOnce() throws {
    let legacy = root.appendingPathComponent("notebook.inkbook")
    let document = Document(pageCount: 3, template: .gridDark)
    _ = try NotebookStorage.open(at: legacy, makePages: { document.pages })
    try writeStroke(into: legacy)
    let library = try makeLibrary()
    let made = try XCTUnwrap(LegacyMigration.run(library: library, legacy: legacy))
    XCTAssertEqual(made.title, "Notebook")
    XCTAssertEqual(made.pageCount, 3)
    XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path), "moved, not copied")
    XCTAssertEqual(try strokeCount(in: library.packageURL(made.id)), 1, "the writing came along")
    // Again (a later launch): nothing more, even if a directory of that name shows up.
    _ = try NotebookStorage.open(at: legacy, makePages: { document.pages })
    XCTAssertNil(LegacyMigration.run(library: try makeLibrary(), legacy: legacy))
    XCTAssertEqual(try makeLibrary().records.count, 1)
  }

  func testANotebookThatCannotBeReadStaysWhereItIsAndIsTriedAgain() throws {
    let legacy = root.appendingPathComponent("notebook.inkbook")
    let document = Document(pageCount: 2, template: .gridDark)
    _ = try NotebookStorage.open(at: legacy, makePages: { document.pages })
    let manifest = legacy.appendingPathComponent(NotebookPackage.manifestName)
    let good = try Data(contentsOf: manifest)
    try Data("damaged".utf8).write(to: manifest)
    let library = try makeLibrary()
    XCTAssertNil(LegacyMigration.run(library: library, legacy: legacy))
    XCTAssertFalse(library.legacyMigrated, "not remembered as done: the next launch tries again")
    XCTAssertFalse(try makeLibrary().legacyMigrated)
    XCTAssertTrue(FileManager.default.fileExists(atPath: manifest.path), "left where it was")
    XCTAssertTrue(library.records.isEmpty)
    // A later build that reads it moves it then.
    try good.write(to: manifest)
    let made = try XCTUnwrap(LegacyMigration.run(library: try makeLibrary(), legacy: legacy))
    XCTAssertEqual(made.pageCount, 2)
  }

  func testAPackageTheIndexDoesNotListIsListedAgain() throws {
    // The app stopped between moving a package in and writing the index: the package must not become invisible.
    let library = try makeLibrary()
    let kept = try library.create(title: "Kept", template: .gridDark)
    let stray = UUID()
    let document = Document(pageCount: 2, template: .gridDark)
    _ = try NotebookStorage.open(at: library.packageURL(stray), makePages: { document.pages })
    try writeStroke(into: library.packageURL(stray))
    let reopened = try makeLibrary()
    XCTAssertEqual(Set(reopened.records.map { $0.id }), [kept.id, stray])
    XCTAssertEqual(reopened.record(stray)?.title, NotebookLibrary.recoveredTitle)
    XCTAssertEqual(reopened.record(stray)?.pageCount, 2)
    XCTAssertEqual(try makeLibrary().records.count, 2, "listed once")
  }

  func testNothingToMigrateIsRememberedToo() throws {
    let library = try makeLibrary()
    XCTAssertNil(LegacyMigration.run(library: library, legacy: root.appendingPathComponent("notebook.inkbook")))
    XCTAssertTrue(library.legacyMigrated)
    XCTAssertTrue(library.records.isEmpty)
  }

  // MARK: Tabs

  func testTabsOpenFocusCloseAndPersist() {
    let persistence = MemoryTabPersistence()
    let tabs = OpenTabs(persistence: persistence)
    let a = UUID(), b = UUID(), c = UUID()
    tabs.open(a); tabs.open(b); tabs.open(c)
    XCTAssertEqual(tabs.open, [a, b, c])
    XCTAssertEqual(tabs.active, c)
    tabs.open(a)
    XCTAssertEqual(tabs.open, [a, b, c], "opening an open notebook focuses its tab")
    XCTAssertEqual(tabs.active, a)
    tabs.close(a)
    XCTAssertEqual(tabs.active, b, "closing the front tab brings its neighbour")
    tabs.close(c)
    XCTAssertEqual(tabs.active, b)
    tabs.showLibrary()
    XCTAssertNil(tabs.active)
    XCTAssertEqual(tabs.open, [b])
    let relaunched = OpenTabs(persistence: persistence)
    XCTAssertEqual(relaunched.open, [b])
    XCTAssertNil(relaunched.active)
    tabs.open(b)
    tabs.close(b)
    XCTAssertNil(tabs.active, "the last tab closed shows the library")
  }

  func testPruneDropsTabsOfDeletedNotebooks() {
    let tabs = OpenTabs(persistence: MemoryTabPersistence())
    let a = UUID(), b = UUID(), c = UUID()
    tabs.open(a); tabs.open(b); tabs.open(c)
    tabs.prune(keeping: [a, c])
    XCTAssertEqual(tabs.open, [a, c])
    XCTAssertEqual(tabs.active, c)
    tabs.open(a)
    tabs.prune(keeping: [c])
    XCTAssertEqual(tabs.active, c)
  }

  func testDefaultsPersistenceRoundTrip() {
    let defaults = UserDefaults(suiteName: "ink-tabs-\(UUID().uuidString)")!
    let a = UUID(), b = UUID()
    DefaultsTabPersistence(defaults: defaults).save(open: [a, b], active: b)
    let loaded = DefaultsTabPersistence(defaults: defaults).load()
    XCTAssertEqual(loaded.open, [a, b])
    XCTAssertEqual(loaded.active, b)
    XCTAssertEqual(OpenTabs(persistence: DefaultsTabPersistence(defaults: defaults)).active, b)
  }

  // MARK: Settings

  func testSettingsPinATestRunToItsOwnServer() {
    let defaults = UserDefaults(suiteName: "ink-settings-\(UUID().uuidString)")!
    let tokens = MemoryTokenStore()
    let prod = SyncSettings(defaults: defaults, tokens: tokens)
    XCTAssertEqual(prod.effectiveBaseURL?.absoluteString, SyncSettings.productionURL)
    prod.serverURL = "  http://192.168.1.5:8080/  "
    XCTAssertEqual(prod.effectiveBaseURL?.absoluteString, "http://192.168.1.5:8080")
    prod.serverURL = "not a url"
    XCTAssertNil(prod.effectiveBaseURL)
    prod.serverURL = "ftp://x"
    XCTAssertNil(prod.effectiveBaseURL)

    let noServer = SyncSettings(defaults: defaults, tokens: tokens, isTestRun: true)
    XCTAssertNil(noServer.effectiveBaseURL, "a test run without a test server has none: it can never reach production")
    XCTAssertFalse(noServer.isSyncAvailable)
    let pinned = SyncSettings(defaults: defaults, tokens: tokens, isTestRun: true, testURL: "http://127.0.0.1:9999")
    XCTAssertEqual(pinned.effectiveBaseURL?.absoluteString, "http://127.0.0.1:9999", "the test server wins over whatever is stored")
    XCTAssertEqual(noServer.token, "")
    noServer.token = " abc "
    XCTAssertEqual(tokens.token(), " abc ", "the token store keeps what it is given (the keychain one trims)")
  }

  func testASavedOldDomainMovesToTheTailnetOnceAndAnythingElseStays() {
    let defaults = UserDefaults(suiteName: "ink-test-\(UUID().uuidString)")!
    defaults.set(" https://twozero-api.wq0x2e82a.com/ ", forKey: "ravenink.serverURL")
    let moved = SyncSettings(defaults: defaults, tokens: MemoryTokenStore("kept"))
    XCTAssertEqual(moved.serverURL, "https://0x2e82a.tailc92ff8.ts.net:8443")
    XCTAssertEqual(moved.effectiveBaseURL?.absoluteString, SyncSettings.productionURL)
    XCTAssertEqual(moved.token, "kept", "a token already on the device is still sent")
    moved.serverURL = "https://twozero-api.wq0x2e82a.com"
    XCTAssertEqual(moved.serverURL, SyncSettings.productionURL, "the old domain typed in settings means the tailnet address at once")
    XCTAssertEqual(SyncSettings(defaults: defaults, tokens: MemoryTokenStore()).serverURL, SyncSettings.productionURL, "an address typed later is moved on the next launch too")
    defaults.set("http://192.168.1.5:8080", forKey: "ravenink.serverURL")
    XCTAssertEqual(SyncSettings(defaults: defaults, tokens: MemoryTokenStore()).serverURL, "http://192.168.1.5:8080", "another server is left alone")
  }

  func testATestRunReachesOnlyALoopbackServer() {
    let defaults = UserDefaults(suiteName: "ink-test-\(UUID().uuidString)")!
    XCTAssertNil(SyncSettings(defaults: defaults, tokens: MemoryTokenStore(), isTestRun: true).effectiveBaseURL, "no test server: no sync")
    XCTAssertNil(SyncSettings(defaults: defaults, tokens: MemoryTokenStore(), isTestRun: true, testURL: SyncSettings.productionURL).effectiveBaseURL)
    XCTAssertNil(SyncSettings(defaults: defaults, tokens: MemoryTokenStore(), isTestRun: true, testURL: "http://192.168.1.5:8080").effectiveBaseURL)
    XCTAssertEqual(SyncSettings(defaults: defaults, tokens: MemoryTokenStore(), isTestRun: true, testURL: "http://127.0.0.1:5000").effectiveBaseURL?.absoluteString, "http://127.0.0.1:5000")
  }
}

final class LibrarySortTests: XCTestCase {
  func records() throws -> (NotebookLibrary, [NotebookRecord]) {
    let clock = TestClock()
    let library = try NotebookLibrary(root: temporaryDirectory("sort"), now: clock.now)
    var made: [NotebookRecord] = []
    for title in ["banana", "Apple", "cherry"] {
      made.append(try library.create(title: title, template: .gridDark))
      clock.tick()
    }
    clock.tick()
    library.rename(made[0].id, to: "banana")   // banana is now the most recently modified, but the oldest
    return (library, made)
  }

  func titles(_ library: NotebookLibrary, _ sort: LibrarySort) -> [String] { library.records(in: .all, sort: sort).map { $0.title } }

  func testTheThreeOrders() throws {
    let (library, _) = try records()
    XCTAssertEqual(titles(library, .modified), ["banana", "cherry", "Apple"])
    XCTAssertEqual(titles(library, .created), ["cherry", "Apple", "banana"])
    XCTAssertEqual(titles(library, .title), ["Apple", "banana", "cherry"])
  }

  func testBookmarkedNotebooksComeFirstInEveryOrder() throws {
    let (library, made) = try records()
    library.setBookmarked(made[1].id, true)   // Apple
    for sort in LibrarySort.allCases { XCTAssertEqual(titles(library, sort).first, "Apple", "\(sort)") }
  }

  func testNoSortKeepsTheLibrarysOwnOrderAndTheSectionsStillFilter() throws {
    let (library, made) = try records()
    XCTAssertEqual(library.records(in: .all).map { $0.title }, ["banana", "cherry", "Apple"])
    library.setBookmarked(made[2].id, true)
    XCTAssertEqual(library.records(in: .bookmarked, sort: .title).map { $0.title }, ["cherry"])
    XCTAssertEqual(library.records(in: .all, search: "AN", sort: .title).map { $0.title }, ["banana"])
  }

  func testLabelsAreNamedForThePerson() {
    XCTAssertEqual(LibrarySort.allCases.map { $0.label }, ["Modified (new to old)", "Created (new to old)", "Title (A to Z)"])
  }
}
