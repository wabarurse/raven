import XCTest
@testable import InkCore

/// Generation 2 of the notebook file (F6): a directory with a file per page, loaded lazily and saved per page off the main thread.
final class PackageTests: XCTestCase {
  var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ink-package-\(UUID().uuidString)")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  func makeNotebook(pages: Int = 4, strokesPerPage: Int = 40) -> (Document, StrokeStore) {
    let doc = Document(pageCount: pages)
    let store = StrokeStore()
    for (i, page) in doc.pages.enumerated() where i != 2 {   // page 3 stays empty
      SampleContent.fillWithHandwriting(page: page, count: strokesPerPage, seed: UInt64(i + 1), store: store)
    }
    return (doc, store)
  }

  func pageFile(_ page: Page) -> URL {
    directory.appendingPathComponent(NotebookPackage.pagesDirectory).appendingPathComponent(NotebookPackage.fileName(for: page.id))
  }

  func save(_ doc: Document, _ store: StrokeStore) throws -> NotebookStorage {
    let (storage, _) = try NotebookStorage.open(at: directory, makePages: { doc.pages })
    var all: [PageID: [Stroke]] = [:]
    for page in doc.pages { all[page.id] = store.strokes(on: page.id)?.strokes ?? [] }
    try storage.write(pages: doc.pages, strokes: all)
    return storage
  }

  // MARK: Format

  func testManifestAndPageFilesRoundTripExactly() throws {
    let (doc, store) = makeNotebook()
    _ = try save(doc, store)
    let back = try NotebookStorage.readAll(at: directory)
    XCTAssertEqual(back.pages, doc.pages)
    for page in doc.pages {
      XCTAssertEqual(back.strokes[page.id] ?? [], store.strokes(on: page.id)?.strokes ?? [], "page \(page.id)")
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: pageFile(doc.pages[2]).path), "an empty page has no file")
    XCTAssertEqual(try NotebookFile.load(from: directory).pages, doc.pages, "NotebookFile.load reads a directory")
  }

  func testNewerVersionsAreRefusedAndDamageIsAnError() throws {
    let (doc, store) = makeNotebook()
    _ = try save(doc, store)
    let manifest = directory.appendingPathComponent(NotebookPackage.manifestName)
    var data = try Data(contentsOf: manifest)

    // A newer version in the header (and a matching checksum, so only the version can be the reason).
    var newer = data
    newer[4] = UInt8(NotebookPackage.currentVersion + 1)
    let body = newer.prefix(newer.count - 4)
    var crc = CRC32.checksum(Data(body)).littleEndian
    newer.replaceSubrange((newer.count - 4)..<newer.count, with: withUnsafeBytes(of: &crc) { Data($0) })
    XCTAssertThrowsError(try NotebookPackage.decodeManifest(newer)) { XCTAssertEqual($0 as? NotebookArchive.Failure, .unsupportedVersion(NotebookPackage.currentVersion + 1)) }

    data[data.count / 2] ^= 0xFF
    XCTAssertThrowsError(try NotebookPackage.decodeManifest(data)) { XCTAssertEqual($0 as? NotebookArchive.Failure, .checksumMismatch) }

    let file = try Data(contentsOf: pageFile(doc.pages[0]))
    var bad = file
    bad[bad.count / 2] ^= 0x55
    XCTAssertThrowsError(try NotebookPackage.decodePageFile(bad)) { XCTAssertEqual($0 as? NotebookArchive.Failure, .checksumMismatch) }
    XCTAssertThrowsError(try NotebookPackage.decodePageFile(file.prefix(file.count - 9))) 
    XCTAssertEqual(try NotebookPackage.decodePageFile(file).strokes, store.strokes(on: doc.pages[0].id)?.strokes)
  }

  func testTheOldSingleFileStillLoads() throws {
    let (doc, store) = makeNotebook()
    let flat = directory.appendingPathExtension("rink")
    defer { try? FileManager.default.removeItem(at: flat) }
    try NotebookFile.save(document: doc, strokes: store, to: flat)
    let back = try NotebookFile.load(from: flat)
    XCTAssertEqual(back.pages, doc.pages)
    XCTAssertEqual(back.strokes[doc.pages[0].id], store.strokes(on: doc.pages[0].id)?.strokes)
  }

  // MARK: Lazy loading

  func testOpeningReadsNoStrokesAndAPageLoadsOnFirstTouch() throws {
    let (doc, store) = makeNotebook()
    _ = try save(doc, store)

    let (storage, pages) = try NotebookStorage.open(at: directory, makePages: { XCTFail("exists"); return [] })
    XCTAssertEqual(pages, doc.pages)
    let lazy = StrokeStore()
    lazy.attach(source: storage)
    XCTAssertEqual(lazy.totalStrokeCount, 0, "nothing read at open")
    XCTAssertFalse(lazy.isLoaded(pages[0].id))
    lazy.ensureLoaded(pages[0].id)
    XCTAssertTrue(lazy.isLoaded(pages[0].id))
    XCTAssertEqual(lazy.strokes(on: pages[0].id)?.strokes, store.strokes(on: pages[0].id)?.strokes)
    XCTAssertEqual(lazy.strokeCount(on: pages[1].id), 0, "the others are still not read")
    // Writing to an unread page reads it first, so the page is whole.
    lazy.append(Stroke(id: lazy.makeStrokeID(), color: InkColor(hex: 1), nodes: [StrokeNode(x: 1, y: 1, r: 1)]), to: pages[1].id)
    XCTAssertEqual(lazy.strokeCount(on: pages[1].id), store.strokeCount(on: pages[1].id) + 1)
    XCTAssertGreaterThan(lazy.makeStrokeID().raw, store.strokes(on: pages[0].id)!.strokes.map { $0.id.raw }.max()!, "new ids stay above loaded ones")
  }

  /// A stroke drawn before any page is read gets an id above every id in the file, read or not (it used to start at 1
  /// and collide with the strokes of pages not read yet).
  func testNewIDsAreAboveEveryIDInTheFileBeforeAnyPageIsRead() throws {
    let (doc, store) = makeNotebook()
    _ = try save(doc, store)
    let (storage, _) = try NotebookStorage.open(at: directory, makePages: { [] })
    let lazy = StrokeStore()
    lazy.attach(source: storage)
    let highest = doc.pages.compactMap { store.strokes(on: $0.id)?.strokes.map { $0.id.raw }.max() }.max()!
    XCTAssertGreaterThan(lazy.makeStrokeID().raw, highest)
  }

  func testPrefetchReadsOffTheMainThreadAndAppliesOnIt() throws {
    let (doc, store) = makeNotebook()
    _ = try save(doc, store)
    let (storage, pages) = try NotebookStorage.open(at: directory, makePages: { [] })
    let lazy = StrokeStore()
    let rec = StrokeStoreTests.Recorder()
    lazy.observers.add(rec)
    lazy.attach(source: storage)
    let done = expectation(description: "prefetched")
    done.expectedFulfillmentCount = 2   // pages 1 and 2 have strokes; 3 is empty and is skipped
    lazy.prefetch([pages[0].id, pages[1].id, pages[2].id]) {
      XCTAssertTrue(Thread.isMainThread)
      done.fulfill()
    }
    wait(for: [done], timeout: 10)
    XCTAssertEqual(lazy.strokes(on: pages[0].id)?.strokes, store.strokes(on: pages[0].id)?.strokes)
    XCTAssertEqual(lazy.strokes(on: pages[1].id)?.strokes, store.strokes(on: pages[1].id)?.strokes)
    XCTAssertTrue(rec.events.allSatisfy { if case .loaded = $0.1 { return true } else { return false } }, "loads are announced as loads, not edits")
    lazy.prefetch([pages[0].id])   // already in memory: no second copy
    XCTAssertEqual(lazy.strokeCount(on: pages[0].id), store.strokeCount(on: pages[0].id))
  }

  func testADamagedPageFileShowsEmptyAndIsListed() throws {
    let (doc, store) = makeNotebook()
    _ = try save(doc, store)
    try Data("junk".utf8).write(to: pageFile(doc.pages[0]))
    let (storage, pages) = try NotebookStorage.open(at: directory, makePages: { [] })
    let lazy = StrokeStore()
    lazy.attach(source: storage)
    lazy.ensureLoaded(pages[0].id)
    XCTAssertEqual(lazy.strokeCount(on: pages[0].id), 0)
    XCTAssertEqual(lazy.unreadablePages, [pages[0].id])
    lazy.ensureLoaded(pages[1].id)
    XCTAssertGreaterThan(lazy.strokeCount(on: pages[1].id), 0, "the other pages are fine")
  }

  func testAPageThatWentFromNoStrokesToSomeSurvivesACrashBeforeTheManifest() throws {
    let (doc, store) = makeNotebook()
    _ = try save(doc, store)   // page 3 (index 2) is empty: no file, manifest count 0
    let empty = doc.pages[2]
    XCTAssertFalse(FileManager.default.fileExists(atPath: pageFile(empty).path))
    // The app dies after the page file of the first stroke is written and before the manifest.
    let stroke = Stroke(id: StrokeID(9_000), color: InkColor(hex: 0xFFFFFF), nodes: [StrokeNode(x: 10, y: 10, r: 2)])
    let directoryURL = pageFile(empty).deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    try NotebookPackage.encodePageFile(empty, strokes: [stroke]).write(to: pageFile(empty), options: .atomic)

    let (storage, pages) = try NotebookStorage.open(at: directory, makePages: { [] })
    XCTAssertTrue(storage.hasStrokes(on: pages[2].id), "the file says the page has strokes though the manifest does not")
    let reopened = StrokeStore()
    reopened.attach(source: storage)
    reopened.ensureLoaded(pages[2].id)
    XCTAssertEqual(reopened.strokes(on: pages[2].id)?.strokes, [stroke])
    XCTAssertTrue(reopened.unreadablePages.isEmpty)
  }

  func testAPageWhoseFileWasRemovedBeforeTheManifestReadsAsEmpty() throws {
    let (doc, store) = makeNotebook()
    _ = try save(doc, store)
    try FileManager.default.removeItem(at: pageFile(doc.pages[0]))   // erased empty, died before the manifest
    let (storage, pages) = try NotebookStorage.open(at: directory, makePages: { [] })
    let reopened = StrokeStore()
    reopened.attach(source: storage)
    reopened.ensureLoaded(pages[0].id)
    XCTAssertEqual(reopened.strokeCount(on: pages[0].id), 0)
    XCTAssertTrue(reopened.unreadablePages.isEmpty, "that is not damage")
  }

  func testAnUnreadablePageIsNeverOverwrittenByTheNextEdit() throws {
    let (doc, store) = makeNotebook()
    _ = try save(doc, store)
    let junk = Data("junk".utf8)
    try junk.write(to: pageFile(doc.pages[0]))
    let (storage, pages) = try NotebookStorage.open(at: directory, makePages: { [] })
    let live = StrokeStore()
    live.attach(source: storage)
    let document = Document(pages: pages)
    let saver = Autosaver(storage: storage, document: document, store: live, delay: 60, maximumDelay: 60)
    live.ensureLoaded(pages[0].id)
    XCTAssertEqual(live.unreadablePages, [pages[0].id])

    live.append(Stroke(id: live.makeStrokeID(), color: InkColor(hex: 1), nodes: [StrokeNode(x: 3, y: 3, r: 1)]), to: pages[0].id)
    live.append(Stroke(id: live.makeStrokeID(), color: InkColor(hex: 1), nodes: [StrokeNode(x: 4, y: 4, r: 1)]), to: pages[1].id)
    saver.flush()
    saver.waitUntilWritten()
    XCTAssertEqual(try Data(contentsOf: pageFile(pages[0])), junk, "the damaged file is still there, untouched")
    XCTAssertEqual(saver.heldBackPages, [pages[0].id])
    XCTAssertEqual(try storage.readStrokes(for: pages[1].id).count, store.strokeCount(on: pages[1].id) + 1, "other pages are saved as usual")
  }

  func testOnlyTheOpenThatCreatesANotebookSaysSo() throws {
    let (first, _) = try NotebookStorage.open(at: directory, makePages: { Document(pageCount: 2).pages })
    XCTAssertTrue(first.wasCreated, "launch flags may fill a notebook this open created")
    let (again, _) = try NotebookStorage.open(at: directory, makePages: { Document(pageCount: 9).pages })
    XCTAssertFalse(again.wasCreated, "and never one that was already there")
  }

  func testAMissingNotebookIsCreatedAndAStrayFileIsRefused() throws {
    let (storage, pages) = try NotebookStorage.open(at: directory, makePages: { Document(pageCount: 2).pages })
    XCTAssertEqual(pages.count, 2)
    XCTAssertEqual(try NotebookStorage.readAll(at: storage.url).pages, pages)
    let file = directory.appendingPathExtension("x")
    try Data("x".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    XCTAssertThrowsError(try NotebookStorage.open(at: file, makePages: { [] }))
    XCTAssertThrowsError(try NotebookStorage.readAll(at: directory.appendingPathExtension("none")))
  }

  // MARK: Autosave

  func testAutosaveWritesOnlyTheChangedPageOffTheMainThread() throws {
    let (doc, store) = makeNotebook()
    _ = try save(doc, store)
    let (storage, pages) = try NotebookStorage.open(at: directory, makePages: { [] })
    let live = StrokeStore()
    live.attach(source: storage)
    let document = Document(pages: pages)
    let saver = Autosaver(storage: storage, document: document, store: live, delay: 0.05, maximumDelay: 1)
    let before = try FileManager.default.attributesOfItem(atPath: pageFile(pages[0]).path)[.modificationDate] as! Date
    Thread.sleep(forTimeInterval: 0.02)

    let wrote = expectation(description: "saved")
    saver.onSaved = { XCTAssertTrue(Thread.isMainThread); wrote.fulfill() }
    let stroke = Stroke(id: live.makeStrokeID(), color: InkColor(hex: 0xFF00FF), nodes: [StrokeNode(x: 5, y: 5, r: 2)])
    live.append(stroke, to: pages[1].id)
    XCTAssertTrue(saver.hasUnsavedChanges)
    wait(for: [wrote], timeout: 10)
    saver.waitUntilWritten()
    XCTAssertEqual(saver.saves, 1)
    XCTAssertNil(saver.lastError)

    let after = try FileManager.default.attributesOfItem(atPath: pageFile(pages[0]).path)[.modificationDate] as! Date
    XCTAssertEqual(before, after, "page 1 was not rewritten")
    let back = try NotebookStorage.readAll(at: directory)
    XCTAssertEqual(back.strokes[pages[1].id]?.last, stroke)
    XCTAssertEqual(back.strokes[pages[1].id]?.count, store.strokeCount(on: pages[1].id) + 1)
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent(NotebookPackage.pagesDirectory).path)
    XCTAssertTrue(leftovers.allSatisfy { $0.hasSuffix(".rinkp") }, "atomic writes leave no temporary files: \(leftovers)")
  }

  func testTheLiveStrokeAndLoadsAreNotSavedAndAddedPagesAre() throws {
    let document = Document(pageCount: 1)
    let store = StrokeStore()
    let (storage, _) = try NotebookStorage.open(at: directory, makePages: { document.pages })
    let saver = Autosaver(storage: storage, document: document, store: store, delay: 60, maximumDelay: 60)
    store.setLive(page: document.pages[0].id, id: store.makeStrokeID(), color: InkColor(hex: 0), nodes: [StrokeNode(x: 1, y: 1, r: 1)])
    XCTAssertFalse(saver.hasUnsavedChanges)
    document.addPage()
    XCTAssertTrue(saver.hasUnsavedChanges, "a page was added: the manifest changed")
    saver.flush()
    saver.waitUntilWritten()
    let expectation = self.expectation(description: "main")
    DispatchQueue.main.async { expectation.fulfill() }
    wait(for: [expectation], timeout: 5)
    XCTAssertEqual(try NotebookStorage.readAll(at: directory).pages.count, 2)
  }

  func testTheAutosaveTimerWaitsForAQuietMomentButNotForever() throws {
    let document = Document(pageCount: 1)
    let store = StrokeStore()
    let (storage, _) = try NotebookStorage.open(at: directory, makePages: { document.pages })
    let saver = Autosaver(storage: storage, document: document, store: store, delay: 0.2, maximumDelay: 0.5)
    let wrote = expectation(description: "saved despite constant changes")
    saver.onSaved = { wrote.fulfill() }
    let start = Date()
    var n = 0
    let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
      n += 1
      store.append(Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0), nodes: [StrokeNode(x: Float(n), y: 1, r: 1)]), to: document.pages[0].id)
    }
    wait(for: [wrote], timeout: 10)
    timer.invalidate()
    XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, "saved within about the maximum delay while the pen kept writing")
    XCTAssertGreaterThan(n, 3)
  }
}
