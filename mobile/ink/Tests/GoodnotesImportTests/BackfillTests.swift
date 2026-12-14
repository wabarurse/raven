import CryptoKit
import XCTest
import GoodnotesDecoder
import GoodnotesFixtures
import InkCore
import InkLibrary
@testable import GoodnotesImport

final class DeterministicIDTests: XCTestCase {
  func testVersion5MatchesTheRFCVector() {
    // The DNS namespace and "www.example.com" give 2ed6657d-e927-568b-95e1-2665a8aea6a2 (the well-known version 5 example).
    let dns = UUID(uuidString: "6BA7B810-9DAD-11D1-80B4-00C04FD430C8")!
    XCTAssertEqual(DeterministicID.uuid5(namespace: dns, name: "www.example.com").uuidString.lowercased(), "2ed6657d-e927-568b-95e1-2665a8aea6a2")
  }

  func testIdsAreStableAndDistinct() {
    let doc = UUID(uuidString: "05884751-0158-4215-AB86-63523CAF407F")!
    XCTAssertEqual(DeterministicID.notebook(documentID: doc), DeterministicID.notebook(documentID: doc))
    let page = DeterministicID.page(goodnotesID: doc)
    XCTAssertNotEqual(page.raw, DeterministicID.notebook(documentID: doc), "a page and a notebook of the same source id differ")
    XCTAssertNotEqual(DeterministicID.image(page: page, index: 0), DeterministicID.image(page: page, index: 1))
    XCTAssertEqual(DeterministicID.image(page: page, index: 3), DeterministicID.image(page: page, index: 3))
    XCTAssertNotEqual(DeterministicID.image(page: page, index: 0).raw, 0)
  }

  /// Pinned (the values come from Python's uuid.uuid5 with the same namespace): they are written into the server's rows by the backfill, so a change would
  /// make every earlier import a different notebook.
  func testTheIdsOfTheOwnersDocumentAreFrozen() {
    XCTAssertEqual(DeterministicID.notebook(documentID: UUID(uuidString: "05884751-0158-4215-AB86-63523CAF407F")!).uuidString.lowercased(), "3ba1eba4-d019-5b7f-b721-fbde7a890936")
    XCTAssertEqual(DeterministicID.page(goodnotesID: UUID(uuidString: "A76CD312-B913-4EC0-B8B3-23009C7D0091")!).raw.uuidString.lowercased(), "bc694d0a-3b5f-54b3-932f-406f06f84481")
  }
}

final class DeterministicConversionTests: TempDirTestCase {
  func testConvertingTwiceGivesTheSameFilesByteForByte() throws {
    let f = sampleFixture(title: "Twice")
    f.pages[1].items.append(.stroke(color: white, start: GNNode(x: 1, y: 1, r: 1), segments: [], z: 7))
    let source = try write(f, as: "t.goodnotes")
    var doc = try GoodnotesReader().read(contentsOf: source).document
    doc.pages[0].items.append(GNItem(z: 9, content: .image(GNImage(data: makeImage(width: 9, height: 9), center: GNPoint(300, 300), size: GNPoint(50, 50)))))
    let a = try NotebookWriter.write(try GoodnotesConverter().convert(doc), to: temp.appendingPathComponent("a.inkbook"))
    let b = try NotebookWriter.write(try GoodnotesConverter().convert(doc), to: temp.appendingPathComponent("b.inkbook"))
    let names = try relativeFiles(a)
    XCTAssertEqual(names, try relativeFiles(b))
    XCTAssertGreaterThan(names.count, 4)
    for name in names { XCTAssertEqual(try Data(contentsOf: a.appendingPathComponent(name)), try Data(contentsOf: b.appendingPathComponent(name)), name) }
  }

  func testTheNotebookAndPageIdsComeFromTheGoodnotesIds() throws {
    let source = try write(sampleFixture(), as: "ids.goodnotes")
    let (doc, _) = try GoodnotesReader().read(contentsOf: source)
    XCTAssertEqual(doc.id?.uuidString, "00000000-0000-4000-8000-0000000000D0")
    XCTAssertEqual(doc.createdAt, Date(timeIntervalSince1970: 1_700_000_000), "the earliest edit time; the reading position's later time is not an edit")
    XCTAssertEqual(doc.modifiedAt, Date(timeIntervalSince1970: 1_700_000_102))
    let converted = try GoodnotesConverter().convert(doc)
    XCTAssertEqual(converted.id, DeterministicID.notebook(documentID: doc.id!))
    XCTAssertEqual(converted.pages.map { $0.id }, doc.pages.map { DeterministicID.page(goodnotesID: $0.id) })
    XCTAssertEqual(converted.coverTone, "light", "a PDF first page")
  }

  func testTheSidecarCarriesWhatTheServerBackfillNeeds() throws {
    let source = try write(sampleFixture(title: "Side"), as: "side.goodnotes")
    let out = temp.appendingPathComponent("out")
    XCTAssertEqual(command([source.path, "--out", out.path]).status, 0)
    let data = try Data(contentsOf: out.appendingPathComponent("Side.backfill.json"))
    let meta = try JSONDecoder().decode(BackfillMetadata.self, from: data)
    XCTAssertEqual(meta.package, "Side.inkbook")
    XCTAssertEqual(meta.title, "Side")
    XCTAssertEqual(meta.pageCount, 2)
    XCTAssertEqual(meta.coverTone, "light")
    XCTAssertEqual(meta.goodnotesDocumentId, "00000000-0000-4000-8000-0000000000d0")
    XCTAssertEqual(meta.createdAt, "2023-11-14T22:13:20Z")
    XCTAssertEqual(meta.editedAt, "2023-11-14T22:15:02Z")
    XCTAssertEqual(UUID(uuidString: meta.notebookId), DeterministicID.notebook(documentID: UUID(uuidString: meta.goodnotesDocumentId!)!))
  }

  /// The Go backfill reads these exact bytes (backend/internal/inkbackfill/testdata/golden): when the converter's output changes on purpose, regenerate them with
  /// `GOODNOTES_WRITE_GOLDEN=1 swift test --filter testTheGoldenPackageForTheServerBackfill` and run the Go tests.
  func testTheGoldenPackageForTheServerBackfill() throws {
    let source = try write(sampleFixture(title: "Golden"), as: "g.goodnotes")
    let out = temp.appendingPathComponent("out")
    let (status, text) = command([source.path, "--out", out.path])
    XCTAssertEqual(status, 0, text)
    let golden = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("backend/internal/inkbackfill/testdata/golden")
    if ProcessInfo.processInfo.environment["GOODNOTES_WRITE_GOLDEN"] != nil {
      try? FileManager.default.removeItem(at: golden)
      try FileManager.default.createDirectory(at: golden.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: out, to: golden)
    }
    let made = try relativeFiles(out)
    XCTAssertEqual(made, try relativeFiles(golden), "the files of the golden package")
    for name in made { XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent(name)), try Data(contentsOf: golden.appendingPathComponent(name)), name) }
  }

  func relativeFiles(_ root: URL) throws -> [String] {
    try FileManager.default.subpathsOfDirectory(atPath: root.path).filter {
      var isDirectory: ObjCBool = false
      FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path, isDirectory: &isDirectory)
      return !isDirectory.boolValue
    }.sorted()
  }
}

final class ImportAgainTests: TempDirTestCase {
  func testImportingTheSameDocumentTwiceMakesOneNotebook() throws {
    let source = try write(sampleFixture(title: "Again"), as: "a.goodnotes")
    let library = try NotebookLibrary(root: temp.appendingPathComponent("lib"))
    let first = try LibraryImporter.adopt(try LibraryImporter.prepare(source), into: library)
    XCTAssertTrue(first.isNew)
    let prepared = try LibraryImporter.prepare(source)
    let second = try LibraryImporter.adopt(prepared, into: library)
    XCTAssertFalse(second.isNew)
    XCTAssertEqual(second.record.id, first.record.id)
    XCTAssertEqual(library.records.count, 1)
    XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.package.path), "the second package is dropped")
  }

  func testTheCommandsLibraryCopyAndTheAppsImportAreTheSameNotebook() throws {
    let source = try write(sampleFixture(title: "Both"), as: "b.goodnotes")
    let root = temp.appendingPathComponent("lib")
    let (status, text) = command([source.path, "--out", temp.appendingPathComponent("out").path, "--into-library", root.path])
    XCTAssertEqual(status, 0, text)
    let library = try NotebookLibrary(root: root)
    let outcome = try LibraryImporter.adopt(try LibraryImporter.prepare(source), into: library)
    XCTAssertFalse(outcome.isNew, "the app's import finds the notebook the tool made")
    XCTAssertEqual(library.records.count, 1)
    let (_, again) = (command([source.path, "--out", temp.appendingPathComponent("out").path, "--overwrite", "--into-library", root.path]).status, command([source.path, "--out", temp.appendingPathComponent("out").path, "--overwrite", "--into-library", root.path]).text)
    XCTAssertTrue(again.contains("already there from an earlier import"), again)
    XCTAssertEqual(try NotebookLibrary(root: root).records.count, 1)
  }

  func testADocumentDeletedHereIsNotImportedAgainBeforeTheSync() throws {
    let source = try write(sampleFixture(title: "Gone"), as: "g.goodnotes")
    let library = try NotebookLibrary(root: temp.appendingPathComponent("lib"))
    let first = try LibraryImporter.adopt(try LibraryImporter.prepare(source), into: library)
    library.delete(first.record.id)
    XCTAssertTrue(try LibraryImporter.adopt(try LibraryImporter.prepare(source), into: library).isNew, "never synced: the delete left nothing behind, so it imports again")
    // A notebook the server knows is only marked deleted until the sync has told the server.
    library.update(first.record.id) { $0.sync.serverRevision = 9 }
    library.delete(first.record.id)
    XCTAssertThrowsError(try LibraryImporter.adopt(try LibraryImporter.prepare(source), into: library)) { XCTAssertEqual($0 as? LibraryImportFailure, .deletedHere(title: "Gone")) }
  }

  func testLibraryAdoptTakesAKnownIdAndRefusesOneItHas() throws {
    let source = try write(sampleFixture(), as: "x.goodnotes")
    let library = try NotebookLibrary(root: temp.appendingPathComponent("lib"))
    let id = UUID()
    let prepared = try LibraryImporter.prepare(source)
    let record = try library.adopt(directory: prepared.package, title: "Known", id: id)
    XCTAssertEqual(record.id, id)
    let second = try LibraryImporter.prepare(source)
    XCTAssertThrowsError(try library.adopt(directory: second.package, title: "Known", id: id)) { XCTAssertEqual($0 as? NotebookLibrary.Failure, .exists(id)) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: second.package.path), "a refused adoption moves nothing")
  }
}
