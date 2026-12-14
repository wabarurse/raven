import XCTest
import GoodnotesDecoder
import GoodnotesFixtures
import InkCore
import InkLibrary
@testable import GoodnotesImport

class TempDirTestCase: XCTestCase {
  var temp: URL!
  override func setUpWithError() throws {
    temp = FileManager.default.temporaryDirectory.appendingPathComponent("gn-import-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
  }
  override func tearDown() { try? FileManager.default.removeItem(at: temp) }

  let white = GNColor(1, 1, 1)
  func sampleFixture(title: String = "Sample") -> GoodnotesFixture {
    let f = GoodnotesFixture()
    f.title = title
    let items: [GoodnotesFixture.Item] = [
      .stroke(color: white, start: GNNode(x: 100, y: 100, r: 1), segments: [(GNNode(x: 120, y: 110, r: 1.2), GNNode(x: 140, y: 100, r: 0.8))], z: 1),
      .line(color: GNColor(0.4, 0.7, 0.9), from: GNPoint(10, 10), to: GNPoint(300, 10), width: 1.3, z: 2),
      .tombstone(z: 3),
    ]
    f.pages = [
      GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: items),
      GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [.stroke(color: white, start: GNNode(x: 5, y: 5, r: 1), segments: [], z: 1)]),
      GoodnotesFixture.Page(id: GoodnotesFixture.pageID(3), order: "c", items: [.tombstone(z: 1)], removed: true),
    ]
    return f
  }

  func write(_ f: GoodnotesFixture, as name: String, in dir: URL? = nil) throws -> URL {
    let url = (dir ?? temp).appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try f.write(to: url)
    return url
  }

  func command(_ args: [String]) -> (status: Int32, text: String) {
    var lines: [String] = []
    let status = ImportCommand.run(args) { lines.append($0) }
    return (status, lines.joined(separator: "\n"))
  }
}

final class NotebookWriterTests: TempDirTestCase {
  func testThePackageReadsBackThroughTheAppsOwnReader() throws {
    let source = try write(sampleFixture(), as: "sample.goodnotes")
    let (doc, _) = try GoodnotesReader().read(contentsOf: source)
    let converted = try GoodnotesConverter().convert(doc)
    let package = try NotebookWriter.write(converted, to: temp.appendingPathComponent("out/Sample.inkbook"))
    let back = try NotebookStorage.readAll(at: package)
    XCTAssertEqual(back.pages, converted.pages)
    XCTAssertEqual(back.pages.count, 2)
    XCTAssertEqual(back.strokes[back.pages[0].id]?.count, 2)
    XCTAssertEqual(back.strokes[back.pages[1].id]?.count, 1)
    XCTAssertEqual(back.strokes[back.pages[0].id]?.map { $0.id.raw }, [1, 2])
    let asset = try XCTUnwrap(back.pages[0].background.pdfPage?.asset)
    XCTAssertEqual(try DirectoryAssetStore(notebook: package).data(for: asset).prefix(4), Data("%PDF".utf8))
    XCTAssertEqual(back.newPageTemplate, .gridDark)
    XCTAssertEqual(try NotebookStorage.open(at: package, makePages: { [] }).storage.nextStrokeID, 4)
  }

  func testAnExistingPackageIsNotReplacedUnlessAsked() throws {
    let source = try write(sampleFixture(), as: "s.goodnotes")
    let converted = try GoodnotesConverter().convert(try GoodnotesReader().read(contentsOf: source).document)
    let url = temp.appendingPathComponent("P.inkbook")
    try NotebookWriter.write(converted, to: url)
    XCTAssertThrowsError(try NotebookWriter.write(converted, to: url)) { XCTAssertEqual($0 as? NotebookWriter.Failure, .exists(url.path)) }
    XCTAssertNoThrow(try NotebookWriter.write(converted, to: url, overwrite: true))
  }

  func testPicturesGoIntoTheAssetsByHashAndReadBack() throws {
    let source = try write(sampleFixture(), as: "s.goodnotes")
    var doc = try GoodnotesReader().read(contentsOf: source).document
    let png = makeImage(width: 12, height: 6)
    doc.pages[1].items.append(GNItem(z: 5, content: .image(GNImage(data: png, center: GNPoint(500, 500), size: GNPoint(120, 60)))))
    let converted = try GoodnotesConverter().convert(doc)
    let package = try NotebookWriter.write(converted, to: temp.appendingPathComponent("Pic.inkbook"))
    let back = try NotebookStorage.readAll(at: package)
    let image = try XCTUnwrap(back.images[back.pages[1].id]?.first)
    XCTAssertEqual(try DirectoryAssetStore(notebook: package).data(for: image.asset), png)
    XCTAssertEqual(image.width, 120 * 612.0 / 1122.0, accuracy: 1e-6)
  }
}

final class ImportCommandTests: TempDirTestCase {
  func testAFileConvertsAndTheReportListsEveryPage() throws {
    let source = try write(sampleFixture(title: "Maths: week 1/2"), as: "maths.goodnotes")
    let out = temp.appendingPathComponent("out")
    let (status, text) = command([source.path, "--out", out.path])
    XCTAssertEqual(status, 0, text)
    XCTAssertTrue(text.contains("page 1  strokes 1 (nodes 3)  lines 1  images 0  erased items dropped 1"), text)
    XCTAssertTrue(text.contains("page 2  strokes 1"), text)
    XCTAssertTrue(text.contains("page left out (in the document's trash)"), text)
    XCTAssertTrue(text.contains("unparsed record types: none"), text)
    XCTAssertTrue(text.contains("1 file(s), 1 converted, 0 failed"), text)
    // The title is made safe as a file name.
    XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("Maths- week 1-2.inkbook/manifest.rinkm").path), text)
  }

  /// A record that is not understood (a kind-99-like pair, an unknown class, a stray descriptor) no longer fails the file: the rest is imported, the report says per page
  /// what was left out, and the bytes are kept in a sidecar beside the package.
  func testUnknownRecordsAreLeftOutReportedPerPageAndKeptInASidecar() throws {
    let f = sampleFixture()
    f.pages[0].items += [.unknown(kind: 9, z: 9), .otherObject(field: 99), .otherObject(field: 99), .strayDescriptor]
    f.pages[1].items.append(.otherObject(field: 12))
    let source = try write(f, as: "odd.goodnotes")
    let out = temp.appendingPathComponent("out")
    let (status, text) = command([source.path, "--out", out.path])
    XCTAssertEqual(status, 0, text)
    XCTAssertTrue(text.contains("LEFT OUT: 1 x item class 9"), text)
    XCTAssertTrue(text.contains("LEFT OUT: 2 x note record with field 99"), text)
    XCTAssertTrue(text.contains("page 2: 1 record left out (1 x note record with field 12)"), text)
    XCTAssertTrue(text.contains("page 1: 4 records left out"), text)
    XCTAssertTrue(text.contains("(not an error without --strict)"), text)
    XCTAssertTrue(text.contains("unknown-records.json"), text)
    XCTAssertEqual(try NotebookStorage.readAll(at: out.appendingPathComponent("Sample.inkbook")).pages.count, 2, "the notebook is imported")
    // The sidecar holds every record's bytes and a readable tree, outside the package.
    let sidecar = try JSONDecoder().decode(UnknownRecordsSidecar.self, from: try Data(contentsOf: out.appendingPathComponent("Sample.unknown-records.json")))
    XCTAssertEqual(sidecar.entries.count, 5)
    XCTAssertEqual(sidecar.entries.filter { $0.label == "note record with field 99" }.count, 2)
    let entry = try XCTUnwrap(sidecar.entries.first { $0.label == "note record with field 12" })
    XCTAssertEqual(entry.page, 2)
    XCTAssertEqual(entry.recordsBase64.count, 2)
    XCTAssertEqual(try ProtoMessage([UInt8](Data(base64Encoded: entry.recordsBase64[1])!)).numbers, [12], "the bytes decode again")
    XCTAssertTrue(entry.tree[1].contains { $0.contains("str \"something else\"") })
    XCTAssertFalse(FileManager.default.contentsOfDirectoryNames(out.appendingPathComponent("Sample.inkbook")).contains { $0.contains("unknown") }, "not inside the package, so never uploaded")
  }

  func testStrictFailsOnAnyUnknownRecordAndWritesNothing() throws {
    let f = sampleFixture()
    f.pages[0].items.append(.otherObject(field: 99))
    let source = try write(f, as: "odd.goodnotes")
    let out = temp.appendingPathComponent("out")
    let (status, text) = command([source.path, "--out", out.path, "--strict"])
    XCTAssertEqual(status, 1, text)
    XCTAssertTrue(text.contains("--strict"), text)
    XCTAssertTrue(text.contains("nothing written"), text)
    XCTAssertFalse(FileManager.default.fileExists(atPath: out.appendingPathComponent("Sample.inkbook").path))
    XCTAssertEqual(command([try write(sampleFixture(), as: "clean.goodnotes").path, "--out", temp.appendingPathComponent("o2").path, "--strict"]).status, 0, "--strict on a clean file passes")
  }

  /// The owner's cs348 notebook: pictures (pasted screenshots) are placed on the page, scaled with the ink, and the file is stored once.
  func testAPictureOnAPageBecomesAPictureItemInPlace() throws {
    let f = sampleFixture()
    f.attachments["00000000-0000-4000-8000-0000000000B1"] = GoodnotesFixture.makeJPEG(width: 40, height: 20)
    f.pages[0].items.append(.picture(attachment: "00000000-0000-4000-8000-0000000000B1", topLeft: GNPoint(112.2, 145.2), size: GNPoint(400, 200), z: 4))
    let source = try write(f, as: "pic.goodnotes")
    let out = temp.appendingPathComponent("out")
    let (status, text) = command([source.path, "--out", out.path, "--strict"])
    XCTAssertEqual(status, 0, text)
    XCTAssertTrue(text.contains("images 1"), text)
    let back = try NotebookStorage.readAll(at: out.appendingPathComponent("Sample.inkbook"))
    let image = try XCTUnwrap(back.images[back.pages[0].id]?.first)
    let scale = 612.0 / 1122.0
    XCTAssertEqual(image.center.x, (112.2 + 200) * scale, accuracy: 0.01)
    XCTAssertEqual(image.center.y, (145.2 + 100) * scale, accuracy: 0.01)
    XCTAssertEqual(image.width, 400 * scale, accuracy: 0.01)
    XCTAssertEqual(image.pixelWidth, 40)
    XCTAssertEqual(try DirectoryAssetStore(notebook: out.appendingPathComponent("Sample.inkbook")).data(for: image.asset).prefix(2), Data([0xFF, 0xD8]))
  }

  func testAFolderConvertsEveryFileAndSameTitlesGetDistinctPackages() throws {
    _ = try write(sampleFixture(title: "Same"), as: "a.goodnotes")
    _ = try write(sampleFixture(title: "Same"), as: "sub/b.GOODNOTES")
    try Data("ignore me".utf8).write(to: temp.appendingPathComponent("notes.txt"))
    let out = temp.appendingPathComponent("out")
    let (status, text) = command([temp.path, "--out", out.path])
    XCTAssertEqual(status, 0, text)
    XCTAssertTrue(text.contains("2 file(s), 2 converted"), text)
    XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("Same.inkbook").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("Same 2.inkbook").path))
  }

  func testOneBadFileFailsTheRunButTheOthersAreStillConverted() throws {
    _ = try write(sampleFixture(title: "Good"), as: "a.goodnotes")
    try Data("not a zip".utf8).write(to: temp.appendingPathComponent("b.goodnotes"))
    let out = temp.appendingPathComponent("out")
    let (status, text) = command([temp.path, "--out", out.path])
    XCTAssertEqual(status, 1)
    XCTAssertTrue(text.contains("1 file(s), 1 converted, 1 failed") || text.contains("2 file(s), 1 converted, 1 failed"), text)
    XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("Good.inkbook").path))
  }

  func testUsageErrorsAndHelp() {
    XCTAssertEqual(command([]).status, 2)
    XCTAssertEqual(command(["x.goodnotes"]).status, 2, "--out is required")
    XCTAssertEqual(command(["--bogus"]).status, 2)
    XCTAssertEqual(command(["a", "b", "--out", "o"]).status, 2)
    XCTAssertEqual(command(["--out"]).status, 2)
    let help = command(["--help"])
    XCTAssertEqual(help.status, 0)
    XCTAssertTrue(help.text.contains("DRY RUN"))
    XCTAssertTrue(command(["--list-types"]).text.contains("tombstone"))
    XCTAssertEqual(command([temp.appendingPathComponent("missing.goodnotes").path, "--out", temp.path]).status, 1)
    XCTAssertEqual(command([temp.path, "--out", temp.appendingPathComponent("o").path]).status, 1, "a folder with no .goodnotes files")
  }

  func testKeepUnitsIncludeRemovedAndOverwriteFlags() throws {
    let source = try write(sampleFixture(), as: "s.goodnotes")
    let out = temp.appendingPathComponent("out")
    XCTAssertEqual(command([source.path, "--out", out.path, "--keep-units", "--include-removed-pages"]).status, 0)
    let back = try NotebookStorage.readAll(at: out.appendingPathComponent("Sample.inkbook"))
    XCTAssertEqual(back.pages.count, 3)
    XCTAssertEqual(back.pages[0].size, Vec2(1122, 1452))
    XCTAssertEqual(command([source.path, "--out", out.path]).status, 1, "the package is already there")
    XCTAssertEqual(command([source.path, "--out", out.path, "--overwrite"]).status, 0)
    XCTAssertEqual(try NotebookStorage.readAll(at: out.appendingPathComponent("Sample.inkbook")).pages.count, 2)
  }

  func testIntoLibraryAddsAnotebookTheAppListsAndKeepsTheWrittenPackage() throws {
    let source = try write(sampleFixture(title: "For the app"), as: "s.goodnotes")
    let out = temp.appendingPathComponent("out")
    let root = temp.appendingPathComponent("library")
    let (status, text) = command([source.path, "--out", out.path, "--into-library", root.path])
    XCTAssertEqual(status, 0, text)
    let library = try NotebookLibrary(root: root)
    let record = try XCTUnwrap(library.records.first)
    XCTAssertEqual(record.title, "For the app")
    XCTAssertEqual(record.pageCount, 2)
    XCTAssertTrue(record.hasPDF)
    XCTAssertTrue(record.sync.dirty, "left for the app's sync: this tool never calls a server")
    XCTAssertEqual(try NotebookStorage.readAll(at: library.packageURL(record.id)).pages.count, 2)
    XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("For the app.inkbook").path), "the written package stays")
    XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".import-") }, "no staging left behind")
  }

  /// The owner's real file, when its path is given (`GOODNOTES_FILE=/path/to/file.goodnotes swift test --filter RealFile`). Skipped otherwise: the file is the
  /// owner's notes and is not in the repository.
  func testRealFileWhenGivenByTheEnvironment() throws {
    guard let path = ProcessInfo.processInfo.environment["GOODNOTES_FILE"] else { throw XCTSkip("set GOODNOTES_FILE to a .goodnotes file to run this") }
    let (status, text) = command([path, "--out", temp.appendingPathComponent("out").path])
    XCTAssertEqual(status, 0, text)
    XCTAssertTrue(text.contains("unparsed record types: none"), text)
    let package = try FileManager.default.contentsOfDirectory(at: temp.appendingPathComponent("out"), includingPropertiesForKeys: nil).first { $0.pathExtension == "inkbook" }
    let back = try NotebookStorage.readAll(at: try XCTUnwrap(package))
    XCTAssertGreaterThan(back.pages.count, 0)
    XCTAssertGreaterThan(back.strokes.values.reduce(0) { $0 + $1.count }, 0)
    print(text)
  }
}

final class LibraryImporterTests: TempDirTestCase {
  func testPrepareThenAdoptPutsTheNotebookInTheLibraryWithoutTouchingTheSource() throws {
    let source = try write(sampleFixture(title: "In the app"), as: "s.goodnotes")
    let before = try Data(contentsOf: source)
    let prepared = try LibraryImporter.prepare(source)
    XCTAssertEqual(prepared.summary, GoodnotesImportSummary(title: "In the app", pages: 2, strokes: 3, images: 0, removedPages: 1, notes: []))
    XCTAssertTrue(FileManager.default.fileExists(atPath: prepared.package.appendingPathComponent("manifest.rinkm").path))
    let library = try NotebookLibrary(root: temp.appendingPathComponent("lib"))
    let outcome = try LibraryImporter.adopt(prepared, into: library)
    let record = outcome.record
    XCTAssertTrue(outcome.isNew)
    XCTAssertEqual(library.records.map { $0.id }, [record.id])
    XCTAssertEqual(record.title, "In the app")
    XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.package.path), "the library moved it")
    XCTAssertEqual(try NotebookStorage.readAll(at: library.packageURL(record.id)).pages.count, 2)
    XCTAssertEqual(try Data(contentsOf: source), before, "the owner's file is only read")
  }

  func testAFileWithAnUnreadableItemImportsTheRestAndTellsWhatWasLeftOut() throws {
    let f = sampleFixture()
    f.pages[0].items.append(.unknown(kind: 5, z: 9))
    f.pages[1].items.append(.otherObject(field: 99))
    let source = try write(f, as: "odd.goodnotes")
    let prepared = try LibraryImporter.prepare(source)
    XCTAssertEqual(prepared.summary.pages, 2)
    XCTAssertEqual(prepared.summary.leftOut, ["page 1: 1 record left out (1 x item class 5)", "page 2: 1 record left out (1 x note record with field 99)"])
    XCTAssertGreaterThan(prepared.summary.leftOutBytes, 0)
    try? FileManager.default.removeItem(at: prepared.package)
    // Strict refuses it.
    var strict = ConversionOptions()
    strict.strict = true
    XCTAssertThrowsError(try LibraryImporter.prepare(source, options: strict)) { error in
      guard case .unparsed(let count, _)? = error as? LibraryImportFailure else { return XCTFail("\(error)") }
      XCTAssertEqual(count, 2)
    }
  }
}

extension FileManager {
  func contentsOfDirectoryNames(_ url: URL) -> [String] { (try? subpathsOfDirectory(atPath: url.path)) ?? [] }
}
