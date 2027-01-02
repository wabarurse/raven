import XCTest
import InkCore
@testable import InkAsk

private final class Recorder: DraftDrawingObserver {
  var added: [String] = []
  var removed: [[String]] = []
  func draft(_ draft: DraftDrawing, didAdd op: DraftOp) { added.append(op.id) }
  func draft(_ draft: DraftDrawing, didRemove ops: [DraftOp]) { removed.append(ops.map(\.id)) }
}

final class DraftDrawingTests: XCTestCase {
  private let notebook = TestNotebook()
  private lazy var draft = DraftDrawing(pages: notebook)
  private let store = StrokeStore()
  private lazy var stack = CommandStack(store: store)

  private func op(_ json: String) -> AskOp { try! JSONDecoder().decode(AskOp.self, from: Data(json.utf8)) }

  /// The owner's ink: a few strokes on every page, and a snapshot of it to compare with later.
  private func ownerInk() -> [[Stroke]] {
    for page in notebook.pages {
      for i in 0..<6 {
        let nodes = StrokeChain.smooth((0..<5).map { StrokeNode(x: Float(20 + i * 30 + $0 * 9), y: Float(40 + $0 * 7), r: 1.2) })
        store.append(Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0x222222), nodes: nodes), to: page.id)
      }
    }
    return snapshot()
  }

  private func snapshot() -> [[Stroke]] { notebook.pages.map { store.strokes(on: $0.id)?.strokes ?? [] } }

  func testTheDraftHoldsTheInkApartAndTellsObserversPerOp() {
    let before = ownerInk()
    let recorder = Recorder()
    draft.observers.add(recorder)
    let drawn = draft.applyDraw(id: "d1", op: op(smallLine))
    let text = draft.applyDraw(id: "d2", op: op(#"{"k":"text","x":30,"y":300,"size":18,"text":"v = d/t","page":1}"#))
    XCTAssertTrue(drawn.ok)
    XCTAssertTrue(text.ok)
    XCTAssertEqual(recorder.added, ["d1", "d2"])
    XCTAssertEqual(draft.strokes(on: notebook.pages[1].id).count, 1, "no page number = the page asked about (2)")
    XCTAssertGreaterThan(draft.strokes(on: notebook.pages[0].id).count, 3, "the text, one stroke per pen stroke of its letters")
    XCTAssertEqual(snapshot(), before, "nothing is in the notebook before keep")
    XCTAssertEqual(drawn.bounds?.x ?? -1, 10 - 1, accuracy: 0.01)

    let undone = draft.applyDraw(id: "d3", op: op(#"{"k":"undo","ids":["d2","nope"]}"#))
    XCTAssertTrue(undone.ok)
    XCTAssertEqual(recorder.removed, [["d2"]])
    XCTAssertEqual(draft.ops.map(\.id), ["d1"])
    let nothing = draft.applyDraw(id: "d4", op: op(#"{"k":"undo","ids":["nope","d2"]}"#))
    XCTAssertTrue(nothing.ok, "undoing what is gone (a restarted reply) is a no-op, not an error")
    XCTAssertEqual(recorder.removed, [["d2"]])
    XCTAssertEqual(snapshot(), before)
  }

  func testKeepIsOneUndoStepAcrossPagesAndTheOwnersInkIsUntouched() {
    let before = ownerInk()
    for (i, json) in [smallLine, #"{"k":"rect","x":50,"y":50,"w":80,"h":40,"page":1}"#, #"{"k":"highlight","x":20,"y":20,"w":200,"h":60,"page":3}"#,
                      #"{"k":"circle"}"#, #"{"k":"ellipse","x":50,"y":50,"w":80,"h":40,"page":9}"#, #"{"k":"text","x":20,"y":500,"size":22,"text":"two pages"}"#].enumerated() {
      _ = draft.applyDraw(id: "d\(i)", op: op(json))
    }
    XCTAssertEqual(draft.ops.count, 4, "the unknown op and the missing page drew nothing")
    let drawnStrokes = draft.ops.flatMap(\.strokes).count
    XCTAssertEqual(snapshot(), before)

    let command = try! XCTUnwrap(draft.keep(into: store))
    XCTAssertTrue(draft.isEmpty)
    XCTAssertTrue(draft.isClosed)
    XCTAssertEqual(snapshot(), before, "keep() only makes the command")
    stack.perform(command)
    XCTAssertEqual(stack.undoCount, 1)
    let after = snapshot()
    XCTAssertEqual(after.reduce(0) { $0 + $1.count }, before.reduce(0) { $0 + $1.count } + drawnStrokes)
    for (page, owner) in zip(after, before) { XCTAssertEqual(Array(page.prefix(owner.count)), owner, "the owner's strokes are first and unchanged") }
    let ids = after.flatMap { $0.map(\.id) }
    XCTAssertEqual(Set(ids).count, ids.count, "no id meets another")
    XCTAssertEqual(stack.nextUndoName, "ask drawing")

    XCTAssertTrue(stack.undo())
    XCTAssertEqual(snapshot(), before, "ONE undo takes the whole drawing off every page")
    XCTAssertFalse(stack.canUndo)
    XCTAssertTrue(stack.redo())
    XCTAssertEqual(snapshot(), after)
    XCTAssertTrue(stack.undo())
    XCTAssertEqual(snapshot(), before)
  }

  func testAHighlightKeepsItsBarsInOneGroup() {
    _ = draft.applyDraw(id: "h", op: op(#"{"k":"highlight","x":20,"y":20,"w":200,"h":100}"#))
    let drafted = draft.ops[0].strokes
    XCTAssertGreaterThan(drafted.count, 2)
    XCTAssertEqual(Set(drafted.map(\.group)).count, 1)
    stack.perform(draft.keep(into: store)!)
    let kept = store.strokes(on: notebook.pages[1].id)!.strokes
    XCTAssertEqual(Set(kept.map(\.group)), [kept[0].id], "the group follows the new ids")
    XCTAssertEqual(kept.count, drafted.count)
  }

  func testClearLeavesNothingAndNothingIsSavedOrDrawnAfterwards() {
    let before = ownerInk()
    let recorder = Recorder()
    draft.observers.add(recorder)
    _ = draft.applyDraw(id: "a", op: op(smallLine))
    _ = draft.applyDraw(id: "b", op: op(smallLine))
    draft.clear()
    XCTAssertTrue(draft.isEmpty)
    XCTAssertEqual(recorder.removed, [["a", "b"]])
    XCTAssertEqual(draft.applyDraw(id: "c", op: op(smallLine)).error, "invalid", "a closed draft draws nothing")
    XCTAssertNil(draft.keep(into: store))
    XCTAssertEqual(snapshot(), before)
    XCTAssertEqual(store.totalStrokeCount, 18)
  }

  func testKeepOfAnEmptyDraftIsNothingAndADuplicateDrawIDIsRefused() {
    XCTAssertNil(DraftDrawing(pages: notebook).keep(into: store))
    XCTAssertTrue(draft.applyDraw(id: "a", op: op(smallLine)).ok)
    XCTAssertEqual(draft.applyDraw(id: "a", op: op(smallLine)).error, "invalid")
    XCTAssertEqual(draft.ops.count, 1)
  }

  func testTheDraftIsBoundedByStrokes() {
    var small = DraftDrawing(pages: notebook)
    let text = #"{"k":"text","x":10,"y":10,"size":12,"text":"\#(String(repeating: "Mm8@% ", count: 160))","maxWidth":590}"#
    var refused = false
    for i in 0..<400 where !refused {
      refused = small.applyDraw(id: "t\(i)", op: op(text)).ok == false
    }
    XCTAssertTrue(refused, "the draft stops at \(DraftDrawing.maximumStrokes) strokes")
    XCTAssertLessThanOrEqual(small.ops.flatMap(\.strokes).count, DraftDrawing.maximumStrokes)
    small = DraftDrawing(pages: notebook)
  }
}
