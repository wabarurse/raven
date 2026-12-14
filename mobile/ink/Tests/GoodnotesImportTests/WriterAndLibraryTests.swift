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

  func relativeFiles(_ root: URL) throws -> [String] {
    try FileManager.default.subpathsOfDirectory(atPath: root.path).filter {
      var isDirectory: ObjCBool = false
      FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path, isDirectory: &isDirectory)
      return !isDirectory.boolValue
    }.sorted()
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
    XCTAssertEqual(prepared.summary.leftOutRecords, 2)
    XCTAssertEqual(try NotebookStorage.readAll(at: prepared.package).pages.count, 2, "the notebook is imported")
    try? FileManager.default.removeItem(at: prepared.package)
  }

  /// The records that were left out are kept as bytes and a readable tree (beside the notebooks, never inside a package, so never uploaded).
  func testTheLeftOutRecordsAreKeptInASidecarThatDecodesAgain() throws {
    let f = sampleFixture()
    f.pages[0].items += [.unknown(kind: 9, z: 9), .otherObject(field: 99), .otherObject(field: 99), .strayDescriptor]
    f.pages[1].items.append(.otherObject(field: 12))
    let source = try write(f, as: "odd.goodnotes")
    let (document, report) = try GoodnotesReader().read(contentsOf: source)
    let file = temp.appendingPathComponent("Sample.unknown-records.json")
    try UnknownRecordsSidecar(source: "odd.goodnotes", title: document.title, documentID: document.id?.uuidString.lowercased(), report: report).write(to: file)
    let sidecar = try JSONDecoder().decode(UnknownRecordsSidecar.self, from: try Data(contentsOf: file))
    XCTAssertEqual(sidecar.entries.count, 5)
    XCTAssertEqual(sidecar.entries.filter { $0.label == "note record with field 99" }.count, 2)
    let entry = try XCTUnwrap(sidecar.entries.first { $0.label == "note record with field 12" })
    XCTAssertEqual(entry.page, 2)
    XCTAssertEqual(entry.recordsBase64.count, 2)
    XCTAssertEqual(try ProtoMessage([UInt8](Data(base64Encoded: entry.recordsBase64[1])!)).numbers, [12], "the bytes decode again")
    XCTAssertTrue(entry.tree[1].contains { $0.contains("str \"something else\"") })
    let prepared = try LibraryImporter.prepare(source)
    defer { try? FileManager.default.removeItem(at: prepared.package) }
    XCTAssertFalse(FileManager.default.contentsOfDirectoryNames(prepared.package).contains { $0.contains("unknown") }, "not inside the package")
  }

  /// A picture (a pasted screenshot) is placed on the page, scaled with the ink, and the file is stored once.
  func testAPictureOnAPageBecomesAPictureItemInPlace() throws {
    let f = sampleFixture()
    f.attachments["00000000-0000-4000-8000-0000000000B1"] = GoodnotesFixture.makeJPEG(width: 40, height: 20)
    f.pages[0].items.append(.picture(attachment: "00000000-0000-4000-8000-0000000000B1", topLeft: GNPoint(112.2, 145.2), size: GNPoint(400, 200), z: 4))
    let source = try write(f, as: "pic.goodnotes")
    let prepared = try LibraryImporter.prepare(source)
    defer { try? FileManager.default.removeItem(at: prepared.package) }
    XCTAssertEqual(prepared.summary.images, 1)
    let back = try NotebookStorage.readAll(at: prepared.package)
    let image = try XCTUnwrap(back.images[back.pages[0].id]?.first)
    let scale = 612.0 / 1122.0
    XCTAssertEqual(image.center.x, (112.2 + 200) * scale, accuracy: 0.01)
    XCTAssertEqual(image.center.y, (145.2 + 100) * scale, accuracy: 0.01)
    XCTAssertEqual(image.width, 400 * scale, accuracy: 0.01)
    XCTAssertEqual(image.pixelWidth, 40)
    XCTAssertEqual(try DirectoryAssetStore(notebook: prepared.package).data(for: image.asset).prefix(2), Data([0xFF, 0xD8]))
  }
}

extension FileManager {
  func contentsOfDirectoryNames(_ url: URL) -> [String] { (try? subpathsOfDirectory(atPath: url.path)) ?? [] }
}
