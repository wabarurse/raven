import XCTest
@testable import InkCore

/// Adding, deleting and reordering pages (the page overview): the document, the undo of each, and what the notebook's file does with
/// a page that went (its file is removed by the next save, and a page that comes back by undo is written again).
final class PageCommandTests: XCTestCase {
  var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ink-pages-\(UUID().uuidString).inkbook")
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

  func line(_ store: StrokeStore, _ k: Int) -> Stroke {
    Stroke(id: store.makeStrokeID(), color: InkColor(hex: UInt32(0x304050 + k)), nodes: StrokeChain.line(from: StrokeNode(Vec2(10, 20 + Double(k)), radius: 1), to: StrokeNode(Vec2(80, 60), radius: 2)))
  }

  func ids(_ document: Document) -> [PageID] { document.pages.map { $0.id } }

  func settle() {
    let main = expectation(description: "main")
    DispatchQueue.main.async { main.fulfill() }
    wait(for: [main], timeout: 5)
  }

  struct Rig {
    var document: Document
    var store: StrokeStore
    var images: ImageStore
    var commands: CommandStack
  }

  func rig(pages: Int) -> Rig {
    let document = Document(pageCount: pages, template: .gridDark)
    let store = StrokeStore()
    let images = ImageStore()
    return Rig(document: document, store: store, images: images, commands: CommandStack(content: NotebookContent(strokes: store, images: images)))
  }

  func testAddPageIsUndoableAndRedoKeepsThePage() {
    let r = rig(pages: 2)
    let page = r.document.makeNewPage(after: 0)
    r.commands.perform(AddPageCommand(document: r.document, page: page, at: 1))
    XCTAssertEqual(ids(r.document).count, 3)
    XCTAssertEqual(r.document.pages[1].id, page.id)
    r.commands.undo()
    XCTAssertEqual(r.document.pages.count, 2)
    r.commands.redo()
    XCTAssertEqual(r.document.pages[1].id, page.id, "redo brings back the same page")
  }

  func testDeleteTakesPagesOutAndUndoPutsThemBackWithTheirInk() throws {
    let r = rig(pages: 5)
    let before = ids(r.document)
    let ink = line(r.store, 1)
    r.store.append(ink, to: before[1])
    r.store.append(line(r.store, 2), to: before[3])
    let command = try XCTUnwrap(DeletePagesCommand(document: r.document, ids: [before[1], before[3]]))
    var changes: [DocumentChange] = []
    final class Spy: DocumentObserver {
      var changes: [DocumentChange] = []
      func document(_ document: Document, didChange change: DocumentChange) { changes.append(change) }
    }
    let spy = Spy()
    r.document.observers.add(spy)
    r.commands.perform(command)
    changes = spy.changes
    XCTAssertEqual(ids(r.document), [before[0], before[2], before[4]])
    XCTAssertEqual(changes, [.pagesRemoved(index: 3, count: 1), .pagesRemoved(index: 1, count: 1)], "one run at a time, the last first")
    r.commands.undo()
    XCTAssertEqual(ids(r.document), before)
    XCTAssertEqual(r.store.strokes(on: before[1])?.stroke(ink.id), ink, "the ink is back with the page")
    XCTAssertEqual(r.store.strokeCount(on: before[3]), 1)
    r.commands.redo()
    XCTAssertEqual(r.document.pages.count, 3)
  }

  func testDeleteRefusesToEmptyTheNotebookOrDeleteNothing() {
    let r = rig(pages: 2)
    XCTAssertNil(DeletePagesCommand(document: r.document, ids: Set(ids(r.document))))
    XCTAssertNil(DeletePagesCommand(document: r.document, ids: [PageID()]))
    XCTAssertNil(DeletePagesCommand(document: r.document, ids: []))
  }

  func testMoveReordersAndUndoRestoresTheOrder() throws {
    let r = rig(pages: 4)
    let before = ids(r.document)
    r.commands.perform(try XCTUnwrap(MovePageCommand(document: r.document, from: 0, to: 2)))
    XCTAssertEqual(ids(r.document), [before[1], before[2], before[0], before[3]])
    r.commands.undo()
    XCTAssertEqual(ids(r.document), before)
    XCTAssertNil(MovePageCommand(document: r.document, from: 1, to: 1))
    XCTAssertNil(MovePageCommand(document: r.document, from: 9, to: 0))
    // A target past the end is the last place.
    r.commands.perform(try XCTUnwrap(MovePageCommand(document: r.document, from: 0, to: 99)))
    XCTAssertEqual(ids(r.document).last, before[0])
  }

  // MARK: Storage

  func openRig(pages: Int) throws -> (rig: Rig, storage: NotebookStorage, saver: Autosaver) {
    let r = rig(pages: pages)
    let opened = try NotebookStorage.open(at: directory, makePages: { r.document.pages })
    r.store.attach(source: opened.storage)
    r.images.attach(source: opened.storage)
    let saver = Autosaver(storage: opened.storage, document: r.document, store: r.store, images: r.images, delay: 0.01, maximumDelay: 0.05)
    return (r, opened.storage, saver)
  }

  func pageFiles() -> Set<String> {
    Set(((try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("pages").path)) ?? []).filter { $0.hasSuffix(".rinkp") })
  }

  func save(_ saver: Autosaver) { saver.flush(); saver.waitUntilWritten(); settle() }

  func testSavedDeletionRemovesThePageFileAndTheOrderIsKept() throws {
    let (r, storage, saver) = try openRig(pages: 4)
    let all = ids(r.document)
    for (i, id) in all.enumerated() { r.store.append(line(r.store, i), to: id) }
    save(saver)
    XCTAssertEqual(pageFiles().count, 4)

    r.commands.perform(DeletePagesCommand(document: r.document, ids: [all[1]])!)
    r.commands.perform(MovePageCommand(document: r.document, from: 0, to: 2)!)
    save(saver)
    XCTAssertEqual(pageFiles(), Set([all[0], all[2], all[3]].map { NotebookPackage.fileName(for: $0) }), "the deleted page's file went with the save")

    // Reopened: the pages are in the saved order, with their ink.
    let reopened = try NotebookStorage.readAll(at: directory)
    XCTAssertEqual(reopened.pages.map { $0.id }, [all[2], all[3], all[0]])
    XCTAssertEqual(reopened.strokes[all[0]]?.count, 1)
    XCTAssertNil(reopened.strokes[all[1]])
    _ = storage
  }

  func testUndoingASavedDeletionWritesThePageAgain() throws {
    let (r, _, saver) = try openRig(pages: 3)
    let all = ids(r.document)
    let ink = line(r.store, 7)
    r.store.append(ink, to: all[1])
    save(saver)
    r.commands.perform(DeletePagesCommand(document: r.document, ids: [all[1]])!)
    save(saver)
    XCTAssertFalse(pageFiles().contains(NotebookPackage.fileName(for: all[1])))
    r.commands.undo()
    save(saver)
    let reopened = try NotebookStorage.readAll(at: directory)
    XCTAssertEqual(reopened.pages.map { $0.id }, all)
    XCTAssertEqual(reopened.strokes[all[1]], [ink])
  }

  func testDeletingAPageThatWasNeverOpenedStillUndoesWithItsInk() throws {
    // Write a notebook, then open it again: its pages' strokes are only in their files.
    do {
      let (r, _, saver) = try openRig(pages: 3)
      let all = ids(r.document)
      r.store.append(line(r.store, 3), to: all[2])
      save(saver)
    }
    let opened = try NotebookStorage.open(at: directory, makePages: { [] })
    let document = Document(pages: opened.pages)
    let store = StrokeStore()
    let images = ImageStore()
    store.attach(source: opened.storage)
    images.attach(source: opened.storage)
    let commands = CommandStack(content: NotebookContent(strokes: store, images: images))
    let saver = Autosaver(storage: opened.storage, document: document, store: store, images: images, delay: 0.01, maximumDelay: 0.05)
    let target = document.pages[2].id
    XCTAssertFalse(store.isLoaded(target))
    commands.perform(DeletePagesCommand(document: document, ids: [target])!)
    save(saver)
    XCTAssertFalse(pageFiles().contains(NotebookPackage.fileName(for: target)))
    commands.undo()
    save(saver)
    XCTAssertEqual(try NotebookStorage.readAll(at: directory).strokes[target]?.count, 1)
  }
}
