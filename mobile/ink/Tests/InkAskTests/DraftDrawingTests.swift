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
  private let draft = DraftDrawing(notebook: notebook)
  private let existing = Set(notebook.pages.map(\.id))
  private let store = StrokeStore()
  private lazy var stack = CommandStack(store: store)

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
    let drawn = draft.applyDraw(id: "d1", op: decodeOp(smallLine))
    let text = draft.applyDraw(id: "d2", op: decodeOp(#"{"k":"text","x":30,"y":300,"size":18,"text":"v = d/t","page":1}"#))
    XCTAssertTrue(drawn)
    XCTAssertTrue(text)
    XCTAssertEqual(recorder.added, ["d1", "d2"])
    XCTAssertEqual(draft.strokes(on: notebook.pages[1].id).count, 1, "no page number = the page asked about (2)")
    XCTAssertGreaterThan(draft.strokes(on: notebook.pages[0].id).count, 3, "the text, one stroke per pen stroke of its letters")
    XCTAssertEqual(snapshot(), before, "nothing is in the notebook before keep")

    let undone = draft.applyDraw(id: "d3", op: decodeOp(#"{"k":"undo","ids":["d2","nope"]}"#))
    XCTAssertTrue(undone)
    XCTAssertEqual(recorder.removed, [["d2"]])
    XCTAssertEqual(draft.ops.map(\.id), ["d1"])
    let nothing = draft.applyDraw(id: "d4", op: decodeOp(#"{"k":"undo","ids":["nope","d2"]}"#))
    XCTAssertTrue(nothing, "undoing what is gone (a restarted reply) is a no-op, not an error")
    XCTAssertEqual(recorder.removed, [["d2"]])
    XCTAssertEqual(snapshot(), before)
  }

  func testKeepIsOneUndoStepAcrossPagesAndTheOwnersInkIsUntouched() {
    let before = ownerInk()
    for (i, json) in [smallLine, #"{"k":"rect","x":50,"y":50,"w":80,"h":40,"page":1}"#, #"{"k":"highlight","x":20,"y":20,"w":200,"h":60,"page":3}"#,
                      #"{"k":"circle"}"#, #"{"k":"ellipse","x":50,"y":50,"w":80,"h":40,"page":9}"#, #"{"k":"text","x":20,"y":500,"size":22,"text":"two pages"}"#].enumerated() {
      _ = draft.applyDraw(id: "d\(i)", op: decodeOp(json))
    }
    XCTAssertEqual(draft.ops.count, 4, "the unknown op and the missing page drew nothing")
    let drawnStrokes = draft.ops.flatMap(\.strokes).count
    XCTAssertEqual(snapshot(), before)

    let command = try! XCTUnwrap(draft.keep(into: store, existing: existing))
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

  func testAHighlightIsOneStrokeOfOneSegmentAndStaysOne() {
    _ = draft.applyDraw(id: "h", op: decodeOp(#"{"k":"highlight","x":20,"y":20,"w":200,"h":100}"#))
    let drafted = draft.ops[0].strokes
    XCTAssertEqual(drafted.count, 1, "one band: nothing of it overlaps itself, so it is one even colour on any GPU")
    XCTAssertEqual(drafted[0].segmentCount, 1, "one segment = one instance drawn once")
    stack.perform(draft.keep(into: store, existing: existing)!)
    let kept = store.strokes(on: notebook.pages[1].id)!.strokes
    XCTAssertEqual(kept.count, 1)
    XCTAssertEqual(kept[0].segmentCount, 1)
  }

  func testClearLeavesNothingAndNothingIsSavedOrDrawnAfterwards() {
    let before = ownerInk()
    let recorder = Recorder()
    draft.observers.add(recorder)
    _ = draft.applyDraw(id: "a", op: decodeOp(smallLine))
    _ = draft.applyDraw(id: "b", op: decodeOp(smallLine))
    draft.clear()
    XCTAssertTrue(draft.isEmpty)
    XCTAssertEqual(recorder.removed, [["a", "b"]])
    XCTAssertFalse(draft.applyDraw(id: "c", op: decodeOp(smallLine)), "a closed draft draws nothing")
    XCTAssertNil(draft.keep(into: store, existing: existing))
    XCTAssertEqual(snapshot(), before)
    XCTAssertEqual(store.totalStrokeCount, 18)
  }

  func testKeepOfAnEmptyDraftIsNothingAndADuplicateDrawIDIsRefusedUntilItIsUndone() {
    XCTAssertNil(DraftDrawing(notebook: notebook).keep(into: store, existing: existing))
    XCTAssertTrue(draft.applyDraw(id: "a", op: decodeOp(smallLine)))
    XCTAssertFalse(draft.applyDraw(id: "a", op: decodeOp(smallLine)), "a reply that starts over does not draw on top of itself")
    XCTAssertEqual(draft.ops.count, 1)
    draft.applyDraw(id: "u", op: decodeOp(#"{"k":"undo","ids":["a"]}"#))
    XCTAssertTrue(draft.applyDraw(id: "a", op: decodeOp(smallLine)), "undone and drawn again, better, under the same id")
    XCTAssertEqual(draft.ops.count, 1)
  }

  func testTheDraftIsBoundedByStrokes() {
    let small = DraftDrawing(notebook: notebook)
    let text = #"{"k":"text","x":10,"y":10,"size":12,"text":"\#(String(repeating: "Mm8@% ", count: 160))","maxWidth":590}"#
    var refused = false
    for i in 0..<400 where !refused {
      refused = small.applyDraw(id: "t\(i)", op: decodeOp(text)) == false
    }
    XCTAssertTrue(refused, "the draft stops at \(DraftDrawing.maximumStrokes) strokes")
    XCTAssertLessThanOrEqual(small.ops.flatMap(\.strokes).count, DraftDrawing.maximumStrokes)
  }

  func testTheDraftIsBoundedByTheSizeOfItsStrokes() {
    // The longest line the contract allows, 400 points from edge to edge: 40 000 nodes each.
    let zigzag = decodeOp(#"{"k":"stroke","points":[\#((0..<400).map { $0 % 2 == 0 ? "[0,\($0)]" : "[612,\($0)]" }.joined(separator: ","))]}"#)
    let refused = (0..<2000).first { !draft.applyDraw(id: "z\($0)", op: zigzag) }
    XCTAssertNotNil(refused, "2000 of them would be a gigabyte")
    XCTAssertTrue(draft.applyDraw(id: "u", op: decodeOp(#"{"k":"undo","ids":["z0"]}"#)))
    XCTAssertTrue(draft.applyDraw(id: "again", op: zigzag), "an undone op makes room")
  }

  func testWhatWasDrawnOnAPageDeletedMeanwhileIsDroppedAndTheRestIsStillOneUndoStep() throws {
    let (deleted, left) = (notebook.pages[0].id, notebook.pages[1].id)
    let other = DraftDrawing(notebook: notebook)
    for draft in [draft, other] { XCTAssertTrue(draft.applyDraw(id: "gone", op: decodeOp(#"{"k":"line","from":[10,10],"to":[90,90],"page":1}"#))) }
    XCTAssertTrue(draft.applyDraw(id: "stays", op: decodeOp(smallLine)))
    stack.perform(try XCTUnwrap(draft.keep(into: store, existing: existing.subtracting([deleted]))))
    XCTAssertEqual(store.strokeCount(on: deleted), 0)
    XCTAssertEqual(store.strokeCount(on: left), 1)
    XCTAssertTrue(stack.undo())
    XCTAssertEqual(store.totalStrokeCount, 0)
    XCTAssertNil(other.keep(into: store, existing: existing.subtracting([deleted])), "nothing left: no undo step that does nothing")
  }

}
