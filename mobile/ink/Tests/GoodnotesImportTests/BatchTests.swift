import XCTest
import GoodnotesDecoder
import GoodnotesFixtures
import InkCore
import InkLibrary
@testable import GoodnotesImport

final class BatchImporterTests: TempDirTestCase {
  var library: NotebookLibrary!

  override func setUpWithError() throws {
    try super.setUpWithError()
    library = try NotebookLibrary(root: temp.appendingPathComponent("lib"))
  }

  /// A fixture of its own document: `n` makes its id and title differ.
  func file(_ n: Int, _ configure: (GoodnotesFixture) -> Void = { _ in }) throws -> URL {
    let f = sampleFixture(title: "Notebook \(n)")
    f.documentID = String(format: "00000000-0000-4000-8000-0000000001%02X", n)
    configure(f)
    return try write(f, as: "file\(n).goodnotes")
  }

  func batch(prepare: BatchImporter.Prepare? = nil) -> BatchImporter {
    BatchImporter(prepare: prepare ?? { try LibraryImporter.prepare($0) }, adopt: { [library] in try LibraryImporter.adopt($0, into: library!) })
  }

  func runAll(_ b: BatchImporter, _ urls: [URL], progress: @escaping (BatchProgress) -> Void = { _ in }) -> [BatchItem] {
    XCTAssertTrue(b.enqueue(urls))
    return b.run(progress: progress)
  }

  func testEveryFileBecomesANotebookAndProgressNamesThemInOrder() throws {
    let urls = [try file(1), try file(2), try file(3)]
    var steps: [String] = []
    let items = runAll(batch(), urls) { steps.append($0.text) }
    XCTAssertEqual(steps, ["1 of 3: file1", "2 of 3: file2", "3 of 3: file3"])
    XCTAssertEqual(items.map { $0.name }, ["file1", "file2", "file3"])
    XCTAssertTrue(items.allSatisfy { if case .imported = $0.outcome { return true } else { return false } })
    XCTAssertEqual(Set(library.records.map { $0.title }), ["Notebook 1", "Notebook 2", "Notebook 3"])
    XCTAssertEqual(items.title, "3 of 3 imported")
    XCTAssertEqual(items[0].line, "2 pages, 3 strokes")
  }

  func testABadFileInTheMiddleDoesNotStopTheOthers() throws {
    let bad = temp.appendingPathComponent("broken.goodnotes")
    try Data("not a zip at all, nowhere near".utf8).write(to: bad)
    let items = runAll(batch(), [try file(1), bad, try file(3)])
    XCTAssertEqual(items.count, 3)
    guard case .imported = items[0].outcome, case .failed(let why) = items[1].outcome, case .imported = items[2].outcome else { return XCTFail("\(items)") }
    XCTAssertFalse(why.isEmpty)
    XCTAssertEqual(library.records.count, 2)
    XCTAssertEqual(items.title, "2 of 3 imported, 1 failed")
    XCTAssertTrue(items[1].line.hasPrefix("failed: "))
    XCTAssertNil(items[1].notebook)
  }

  func testRecordsThatAreNotUnderstoodDoNotStopTheFileOrTheBatch() throws {
    let odd = try file(2) { $0.pages[0].items.append(.otherObject(field: 99)); $0.pages[1].items.append(.otherObject(field: 99)) }
    let items = runAll(batch(), [try file(1), odd, try file(3)])
    XCTAssertEqual(items.title, "3 of 3 imported")
    XCTAssertEqual(items[1].summary?.leftOutRecords, 2)
    XCTAssertEqual(items[1].line, "2 pages, 3 strokes; 2 records not imported")
    XCTAssertEqual(items[0].summary?.leftOutRecords, 0)
  }

  func testADuplicateSaysAlreadyInLibraryAndAddsNothing() throws {
    let a = try file(1)
    let again = try write({ let f = sampleFixture(title: "Notebook 1 renamed"); f.documentID = "00000000-0000-4000-8000-000000000101"; return f }(), as: "copy.goodnotes")
    let items = runAll(batch(), [a, a, again, try file(2)])
    guard case .imported(_, let id) = items[0].outcome, case .alreadyInLibrary(_, let id2) = items[1].outcome, case .alreadyInLibrary(_, let id3) = items[2].outcome, case .imported = items[3].outcome else { return XCTFail("\(items)") }
    XCTAssertEqual(id, id2)
    XCTAssertEqual(id, id3, "the same Goodnotes document under another file name and title")
    XCTAssertEqual(library.records.count, 2)
    XCTAssertTrue(items[1].line.hasPrefix("already in library ("))
    XCTAssertEqual(items.title, "2 of 4 imported, 2 already in library")
    // A second run over the same files adds nothing.
    let again2 = runAll(batch(), [a])
    XCTAssertEqual(again2.title, "“file1” is already in your library")
    XCTAssertEqual(library.records.count, 2)
  }

  func testCancelStopsAfterTheCurrentFileAndKeepsTheFinishedOnes() throws {
    let b = batch()
    let items = runAll(b, [try file(1), try file(2), try file(3), try file(4)]) { step in if step.current == 2 { b.cancel() } }
    XCTAssertEqual(items.count, 4)
    guard case .imported = items[0].outcome, case .imported = items[1].outcome, case .cancelled = items[2].outcome, case .cancelled = items[3].outcome else { return XCTFail("\(items)") }
    XCTAssertEqual(library.records.count, 2, "the file in hand finished, the finished one stays")
    XCTAssertEqual(items.title, "2 of 4 imported, 2 cancelled")
    // It can run again after a cancel.
    let more = runAll(b, [try file(5)])
    XCTAssertEqual(library.records.count, 3)
    guard case .imported = more[0].outcome else { return XCTFail("\(more)") }
  }

  func testCancelledFilesAreHandedToDiscardAndTheRowsCarryTrashAndPageNotes() throws {
    var discarded: [String] = []
    let b = BatchImporter(adopt: { [library] in try LibraryImporter.adopt($0, into: library!) }, discard: { discarded.append($0.lastPathComponent) })
    let trashed = try file(1)  // the sample fixture keeps one page in the Goodnotes trash
    let items = runAll(b, [trashed, try file(2), try file(3)]) { step in if step.current == 1 { b.cancel() } }
    XCTAssertEqual(discarded, ["file2.goodnotes", "file3.goodnotes"], "files never read are handed back (the app removes their Inbox copies)")
    XCTAssertEqual(items[0].details, ["1 page from the Goodnotes trash left out"])
    XCTAssertTrue(items[1].details.isEmpty)
  }

  func testFilesAddedWhileItRunsJoinTheSameBatch() throws {
    let b = batch()
    var started = false
    var late: [URL] = []
    late = [try file(3), try file(4)]
    var totals: [Int] = []
    let first = [try file(1), try file(2)]
    XCTAssertTrue(b.enqueue(first))
    let items = b.run { step in
      totals.append(step.total)
      if step.current == 1, !started {
        started = true
        XCTAssertFalse(b.enqueue(late), "a run is going: it takes them")
      }
    }
    XCTAssertEqual(items.map { $0.name }, ["file1", "file2", "file3", "file4"])
    XCTAssertEqual(totals, [2, 4, 4, 4])
    XCTAssertEqual(library.records.count, 4)
  }

  func testOneFileIsInMemoryAtATime() throws {
    // prepare and adopt strictly alternate: the next file is not read before the last one is in the library.
    var log: [String] = []
    let b = BatchImporter(prepare: { url in log.append("prepare \(url.lastPathComponent)"); return try LibraryImporter.prepare(url) },
                          adopt: { [library] prepared in log.append("adopt"); return try LibraryImporter.adopt(prepared, into: library!) })
    _ = runAll(b, [try file(1), try file(2), try file(3)])
    XCTAssertEqual(log, ["prepare file1.goodnotes", "adopt", "prepare file2.goodnotes", "adopt", "prepare file3.goodnotes", "adopt"])
  }

  func testADocumentDeletedHereIsReportedFailedNotFatal() throws {
    let a = try file(1)
    let first = runAll(batch(), [a])
    guard case .imported(_, let id) = first[0].outcome else { return XCTFail() }
    library.update(id) { $0.sync.serverRevision = 4 }
    library.delete(id)
    let items = runAll(batch(), [a, try file(2)])
    guard case .failed(let why) = items[0].outcome, case .imported = items[1].outcome else { return XCTFail("\(items)") }
    XCTAssertTrue(why.contains("deleted on this device"), why)
  }

  func testNothingIsLeftInTheTemporaryDirectoryByAFailedAdoption() throws {
    let b = BatchImporter(adopt: { _ in throw CocoaError(.fileWriteNoPermission) })
    let before = Set((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? [])
    let items = runAll(b, [try file(1)])
    guard case .failed = items[0].outcome else { return XCTFail("\(items)") }
    let leftovers = Set((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []).subtracting(before).filter { $0.hasPrefix("goodnotes-import-") }
    XCTAssertTrue(leftovers.isEmpty, "\(leftovers)")
  }

  func testTheResultTitleForOneFile() {
    let s = GoodnotesImportSummary(title: "T", pages: 1, strokes: 1, images: 0, removedPages: 0, notes: [])
    XCTAssertEqual([BatchItem(name: "x", outcome: .imported(s, notebook: UUID()))].title, "Imported “x”")
    XCTAssertEqual([BatchItem(name: "x", outcome: .failed("no"))].title, "Could not import “x”")
    XCTAssertEqual([BatchItem(name: "x", outcome: .cancelled)].title, "Import cancelled")
  }
}

/// Writes the files the app's UI test imports (`raveninkUITests/GoodnotesFixtures`): `GOODNOTES_WRITE_UI_FIXTURES=1 swift test --filter testWriteTheUITestFixtures`.
final class UITestFixtures: TempDirTestCase {
  func testWriteTheUITestFixtures() throws {
    guard ProcessInfo.processInfo.environment["GOODNOTES_WRITE_UI_FIXTURES"] != nil else { throw XCTSkip("set GOODNOTES_WRITE_UI_FIXTURES=1 to rewrite the UI test fixtures") }
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("raveninkUITests/GoodnotesFixtures")
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func make(_ title: String, _ id: Int, strokes: Int) -> GoodnotesFixture {
      let f = GoodnotesFixture()
      f.title = title
      f.documentID = String(format: "00000000-0000-4000-8000-0000000002%02X", id)
      f.pages = (1...2).map { page in
        GoodnotesFixture.Page(id: GoodnotesFixture.pageID(id * 10 + page), order: "a\(page)", items: (0..<strokes).map { i in
          .stroke(color: GNColor(0.95, 0.95, 0.95), start: GNNode(x: 100 + Float(i) * 60, y: 200 + Float(page) * 100, r: 2), segments: [(GNNode(x: 130 + Float(i) * 60, y: 160 + Float(page) * 100, r: 3), GNNode(x: 160 + Float(i) * 60, y: 200 + Float(page) * 100, r: 2))], z: i + 1)
        })
      }
      return f
    }
    try make("Batch alpha", 1, strokes: 4).write(to: folder.appendingPathComponent("alpha.goodnotes"))
    try make("Batch beta", 2, strokes: 6).write(to: folder.appendingPathComponent("beta.goodnotes"))
    try make("Batch alpha", 1, strokes: 4).write(to: folder.appendingPathComponent("alpha copy.goodnotes"))
    try Data("this is not a goodnotes file".utf8).write(to: folder.appendingPathComponent("broken.goodnotes"))
    let odd = make("Batch gamma", 3, strokes: 2)
    odd.pages[0].items.append(.otherObject(field: 99))
    try odd.write(to: folder.appendingPathComponent("gamma.goodnotes"))
  }
}
