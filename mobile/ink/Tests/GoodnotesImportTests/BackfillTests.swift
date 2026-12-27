import XCTest
import GoodnotesDecoder
import GoodnotesFixtures
import InkCore
import InkLibrary
@testable import GoodnotesImport

final class BackfillSidecarTests: TempDirTestCase {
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
    XCTAssertEqual(meta.stats, BackfillMetadata.Stats(strokes: 3, pictures: 0, pdfPages: 2, pdfFiles: 1, leftOut: 0))
    XCTAssertEqual(meta.createdAt, "2023-11-14T22:13:20Z")
    XCTAssertEqual(meta.editedAt, "2023-11-14T22:15:02Z")
    XCTAssertEqual(UUID(uuidString: meta.notebookId), DeterministicID.notebook(documentID: UUID(uuidString: meta.goodnotesDocumentId!)!))
  }

  /// The backfill script's tests read these exact bytes (scripts/goodnotes-backfill/test/golden): when the converter's output changes on purpose, regenerate them with
  /// `GOODNOTES_WRITE_GOLDEN=1 swift test --filter testTheGoldenPackageForTheBackfillScript` and run the script's tests.
  func testTheGoldenPackageForTheBackfillScript() throws {
    let source = try write(sampleFixture(title: "Golden"), as: "g.goodnotes")
    let out = temp.appendingPathComponent("out")
    let (status, text) = command([source.path, "--out", out.path])
    XCTAssertEqual(status, 0, text)
    let golden = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("mobile/ink/scripts/goodnotes-backfill/test/golden")
    if ProcessInfo.processInfo.environment["GOODNOTES_WRITE_GOLDEN"] != nil {
      try? FileManager.default.removeItem(at: golden)
      try FileManager.default.createDirectory(at: golden.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: out, to: golden)
    }
    let made = try relativeFiles(out)
    XCTAssertEqual(made, try relativeFiles(golden), "the files of the golden package")
    for name in made { XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent(name)), try Data(contentsOf: golden.appendingPathComponent(name)), name) }
  }
}

final class CommandTitleTests: TempDirTestCase {
  func testTitleNamesTheNotebookWithoutChangingItsId() throws {
    let source = try write(sampleFixture(title: "Side"), as: "side.goodnotes")
    let plain = temp.appendingPathComponent("plain")
    let named = temp.appendingPathComponent("named")
    XCTAssertEqual(command([source.path, "--out", plain.path]).status, 0)
    XCTAssertEqual(command([source.path, "--out", named.path, "--title", "math117 / Problems Sets / Side"]).status, 0)
    let before = try JSONDecoder().decode(BackfillMetadata.self, from: try Data(contentsOf: plain.appendingPathComponent("Side.backfill.json")))
    let after = try JSONDecoder().decode(BackfillMetadata.self, from: try Data(contentsOf: named.appendingPathComponent("math117 - Problems Sets - Side.backfill.json")))
    XCTAssertEqual(after.title, "math117 / Problems Sets / Side")
    XCTAssertEqual(after.notebookId, before.notebookId)
    XCTAssertEqual(try Data(contentsOf: named.appendingPathComponent("math117 - Problems Sets - Side.inkbook/manifest.rinkm")), try Data(contentsOf: plain.appendingPathComponent("Side.inkbook/manifest.rinkm")), "same bytes: only the title differs")
  }
}

final class CommandImportAgainTests: TempDirTestCase {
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
}
