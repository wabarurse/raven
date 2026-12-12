import XCTest
import simd
@testable import InkCore

/// The model of the lasso's native options menu: which entries a menu has, when one is wanted, and what each entry does to the notebook
/// (every one that changes it is one undo step).
final class SelectionMenuTests: XCTestCase {
  struct Rig {
    let layout: NotebookLayout
    let store: StrokeStore
    let commands: CommandStack
    let controller: SelectionController
    let clipboard: MemoryClipboard
    var first: PageFrame { layout.frames[0] }
  }

  func makeRig() -> Rig {
    let layout = NotebookLayout(document: Document(pageCount: 2))
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let clipboard = MemoryClipboard()
    let controller = SelectionController(store: store, commands: commands, layout: { layout }, clipboard: clipboard)
    var made: [Stroke] = []
    for k in 0..<6 {
      let x = 30 + Double(k) * 40
      made.append(Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(Vec2(x, 100), radius: 1.5), to: StrokeNode(Vec2(x + 30, 105), radius: 1.5))))
    }
    store.append(contentsOf: made, to: layout.frames[0].id)
    return Rig(layout: layout, store: store, commands: commands, controller: controller, clipboard: clipboard)
  }

  func select(_ rig: Rig) {
    rig.controller.select(loop: [Vec2(0, 80), Vec2(250, 80), Vec2(250, 125), Vec2(0, 125)], on: rig.first)
  }

  func count(_ rig: Rig) -> Int { rig.store.strokes(on: rig.first.id)?.count ?? 0 }

  func testTheEntriesAreTheNativeMenusWordsInOrder() {
    XCTAssertEqual(SelectionMenuItem.items(for: .selection).map { $0.title }, ["Cut", "Copy", "Delete", "Duplicate", "Take Screenshot", "Deselect"])
    XCTAssertEqual(SelectionMenuItem.items(for: .paste).map { $0.title }, ["Paste"])
    XCTAssertEqual(SelectionMenuItem.allCases.filter { $0.isDestructive }, [.delete], "only Delete is destructive")
  }

  func testAMenuIsWantedOnlyAfterATapInsideAndPasteOnlyWithInkOnTheClipboard() {
    let rig = makeRig()
    let state = rig.controller.state
    XCTAssertNil(SelectionMenuItem.wanted(state, clipboardHasInk: true), "nothing selected, nothing offered")
    select(rig)
    XCTAssertNil(SelectionMenuItem.wanted(state, clipboardHasInk: true), "a selection brings no menu by itself")
    rig.controller.toggleMenu()
    XCTAssertEqual(SelectionMenuItem.wanted(state, clipboardHasInk: false), .selection)
    rig.controller.toggleMenu()
    XCTAssertNil(SelectionMenuItem.wanted(state, clipboardHasInk: false), "a second tap hides it")
    rig.controller.clear()
    rig.controller.offerPasteIfPossible(at: Vec2(10, 10))
    XCTAssertNil(SelectionMenuItem.wanted(state, clipboardHasInk: false), "no ink on the clipboard: no offer")
    rig.clipboard.write(archive: ClipboardArchive.encode([StrokeClip(strokes: rig.store.strokes(on: rig.first.id)!.strokes)]), image: nil)
    rig.controller.offerPasteIfPossible(at: Vec2(10, 10))
    XCTAssertEqual(SelectionMenuItem.wanted(state, clipboardHasInk: true), .paste)
  }

  func testEachEntryDoesItsWorkAsOneUndoStepAndTheMenuIsOverAfterIt() throws {
    let rig = makeRig()
    let total = count(rig)
    select(rig)
    let held = try XCTUnwrap(rig.controller.selection).count
    XCTAssertGreaterThan(held, 0)

    rig.controller.toggleMenu()
    XCTAssertTrue(rig.controller.perform(.copy))
    XCTAssertTrue(rig.clipboard.hasInk)
    XCTAssertFalse(rig.controller.state.menuVisible, "an entry ends the menu")
    XCTAssertEqual(rig.commands.undoCount, 0, "copy changes nothing")

    rig.controller.toggleMenu()
    XCTAssertTrue(rig.controller.perform(.duplicate))
    XCTAssertEqual(count(rig), total + held)
    XCTAssertEqual(rig.commands.undoCount, 1)
    rig.commands.undo()
    XCTAssertEqual(count(rig), total)

    select(rig)
    XCTAssertTrue(rig.controller.perform(.cut))
    XCTAssertEqual(count(rig), total - held)
    XCTAssertNil(rig.controller.selection)
    rig.commands.undo()
    XCTAssertEqual(count(rig), total)

    select(rig)
    XCTAssertTrue(rig.controller.perform(.delete))
    XCTAssertEqual(count(rig), total - held)
    rig.commands.undo()
    XCTAssertEqual(count(rig), total)
    rig.commands.redo()
    XCTAssertEqual(count(rig), total - held)
    rig.commands.undo()

    rig.controller.offerPasteIfPossible(at: rig.first.rect.origin + Vec2(300, 500))
    XCTAssertTrue(rig.controller.perform(.paste))
    XCTAssertEqual(count(rig), total + held, "the copy from before is pasted")
    XCTAssertEqual(try XCTUnwrap(rig.controller.selection).count, held, "the pasted ink is the selection")
    XCTAssertNil(rig.controller.state.pasteOffer)
    rig.commands.undo()
    XCTAssertEqual(count(rig), total)
  }

  func testDeselectClearsAndScreenshotIsTheAppsAndLeavesTheSelection() {
    let rig = makeRig()
    select(rig)
    rig.controller.toggleMenu()
    XCTAssertFalse(rig.controller.perform(.screenshot), "the share sheet is the app's: nothing for the controller to do")
    XCTAssertNotNil(rig.controller.selection)
    XCTAssertFalse(rig.controller.state.menuVisible)
    XCTAssertTrue(rig.controller.perform(.deselect))
    XCTAssertNil(rig.controller.selection)
    XCTAssertEqual(rig.commands.undoCount, 0)
    XCTAssertFalse(rig.controller.perform(.paste), "no offer, no paste")
  }
}
