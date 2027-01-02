import XCTest
import InkCore
@testable import InkAsk

/// An answer and its follow-ups are kept together: one Keep puts every draft's ink in the notebook as ONE step of the undo stack.
final class CompositeKeepTests: XCTestCase {
  func testTwoDraftsAreOneUndoStep() {
    let store = StrokeStore()
    let stack = CommandStack(store: store)
    let existing = Set(notebook.pages.map(\.id))
    let first = DraftDrawing(notebook: notebook), second = DraftDrawing(notebook: notebook)
    XCTAssertTrue(first.applyDraw(id: "d1", op: decodeOp(smallLine)).ok)
    XCTAssertTrue(second.applyDraw(id: "d1", op: decodeOp(#"{"k":"rect","x":20,"y":20,"w":80,"h":40}"#)).ok, "a follow-up numbers its draws from d1 again: its own draft, no clash")
    let commands = [first, second].compactMap { $0.keep(into: store, existing: existing) }
    XCTAssertEqual(commands.count, 2)
    stack.perform(AskCompositeCommand(commands))
    let page = notebook.pages[notebook.askedPage - 1].id
    let kept = store.strokes(on: page)?.count ?? 0
    XCTAssertGreaterThanOrEqual(kept, 2)
    XCTAssertEqual(stack.undoCount, 1, "one step")
    XCTAssertTrue(stack.undo())
    XCTAssertEqual(store.strokes(on: page)?.count ?? 0, 0, "one undo takes both drawings off")
    XCTAssertTrue(stack.redo())
    XCTAssertEqual(store.strokes(on: page)?.count, kept, "and one redo puts both back")
  }
}
