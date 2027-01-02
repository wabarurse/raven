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

  func testTheDraftTellsObserversPerOpAndUndoTakesOpsOff() {
    let recorder = Recorder()
    draft.observers.add(recorder)
    XCTAssertTrue(draft.applyDraw(id: "d1", op: decodeOp(smallLine)))
    XCTAssertTrue(draft.applyDraw(id: "d2", op: decodeOp(#"{"k":"text","x":30,"y":300,"size":18,"text":"v = d/t"}"#)))
    XCTAssertEqual(recorder.added, ["d1", "d2"])
    XCTAssertEqual(Set(draft.ops.map(\.page)), [notebook.page.id], "every op is on the card's one page (an op's own page field is ignored)")
    XCTAssertGreaterThan(draft.ops[1].strokes.count, 3, "the text, one stroke per pen stroke of its letters")

    XCTAssertTrue(draft.applyDraw(id: "d3", op: decodeOp(#"{"k":"undo","ids":["d2","nope"]}"#)))
    XCTAssertEqual(recorder.removed, [["d2"]])
    XCTAssertEqual(draft.ops.map(\.id), ["d1"])
    XCTAssertTrue(draft.applyDraw(id: "d4", op: decodeOp(#"{"k":"undo","ids":["nope","d2"]}"#)), "undoing what is gone (a restarted reply) is a no-op, not an error")
    XCTAssertEqual(recorder.removed, [["d2"]])
  }

  func testTheCardIs360WideAndOpsAreCardCoordinates() {
    let cases: [(name: String, json: String, bottom: Double?, maxX: Double?)] = [
      ("a line inside", #"{"k":"line","from":[16,50],"to":[120,50]}"#, 51, 121),
      ("a rect with its text, slid back from the right edge", #"{"k":"rect","x":330,"y":16,"w":84,"h":38,"size":20,"text":"fox"}"#, 55, 360),
      ("a line past the right edge is clipped", #"{"k":"line","from":[300,10],"to":[900,10]}"#, 11, 360),
      ("far below: the card grows down to its limit, not past it", #"{"k":"line","from":[10,5990],"to":[100,9000]}"#, 6000, 11.3),
      ("left of the card, nothing of it", #"{"k":"line","from":[-50,10],"to":[-5,90]}"#, nil, nil),
      ("an op for another page is drawn on the card", #"{"k":"line","from":[10,10],"to":[100,100],"page":3}"#, 101, 101),
      ("unknown kind", #"{"k":"circle"}"#, nil, nil),
    ]
    for item in cases {
      let fresh = DraftDrawing(notebook: notebook)
      let drawn = fresh.applyDraw(id: "a", op: decodeOp(item.json))
      XCTAssertEqual(drawn, item.bottom != nil, item.name)
      guard let bottom = item.bottom, let maxX = item.maxX else { continue }
      XCTAssertEqual(fresh.bottom, bottom, accuracy: 2, item.name)
      let right = fresh.ops.flatMap(\.strokes).compactMap(\.bounds?.maxX).max() ?? 0
      XCTAssertEqual(right, maxX, accuracy: 2, item.name)
    }
  }

  func testAHighlightIsOneStrokeOfOneSegmentAndStaysOne() {
    _ = draft.applyDraw(id: "h", op: decodeOp(#"{"k":"highlight","x":20,"y":20,"w":200,"h":100}"#))
    let drafted = draft.ops[0].strokes
    XCTAssertEqual(drafted.count, 1, "one band: nothing of it overlaps itself, so it is one even colour on any GPU")
    XCTAssertEqual(drafted[0].segmentCount, 1, "one segment = one instance drawn once")
  }

  func testClearLeavesNothingAndNothingIsDrawnAfterwards() {
    let recorder = Recorder()
    draft.observers.add(recorder)
    _ = draft.applyDraw(id: "a", op: decodeOp(smallLine))
    _ = draft.applyDraw(id: "b", op: decodeOp(smallLine))
    draft.clear()
    XCTAssertTrue(draft.isEmpty)
    XCTAssertEqual(recorder.removed, [["a", "b"]])
    XCTAssertFalse(draft.applyDraw(id: "c", op: decodeOp(smallLine)), "a closed draft draws nothing")
  }

  func testADuplicateDrawIDIsRefusedUntilItIsUndone() {
    XCTAssertTrue(draft.applyDraw(id: "a", op: decodeOp(smallLine)))
    XCTAssertFalse(draft.applyDraw(id: "a", op: decodeOp(smallLine)), "a reply that starts over does not draw on top of itself")
    XCTAssertEqual(draft.ops.count, 1)
    draft.applyDraw(id: "u", op: decodeOp(#"{"k":"undo","ids":["a"]}"#))
    XCTAssertTrue(draft.applyDraw(id: "a", op: decodeOp(smallLine)), "undone and drawn again, better, under the same id")
    XCTAssertEqual(draft.ops.count, 1)
  }

  func testTheDraftIsBoundedByStrokes() {
    let small = DraftDrawing(notebook: notebook)
    let text = #"{"k":"text","x":10,"y":10,"size":12,"text":"\#(String(repeating: "Mm8@% ", count: 160))","maxWidth":330}"#
    var refused = false
    for i in 0..<400 where !refused {
      refused = small.applyDraw(id: "t\(i)", op: decodeOp(text)) == false
    }
    XCTAssertTrue(refused, "the draft stops at \(DraftDrawing.maximumStrokes) strokes")
    XCTAssertLessThanOrEqual(small.ops.flatMap(\.strokes).count, DraftDrawing.maximumStrokes)
  }

  func testTheDraftIsBoundedByTheSizeOfItsStrokes() {
    // The longest line the contract allows, 400 points from edge to edge: 40 000 nodes each.
    let zigzag = decodeOp(#"{"k":"stroke","points":[\#((0..<400).map { $0 % 2 == 0 ? "[0,\($0)]" : "[360,\($0)]" }.joined(separator: ","))]}"#)
    let refused = (0..<2000).first { !draft.applyDraw(id: "z\($0)", op: zigzag) }
    XCTAssertNotNil(refused, "2000 of them would be a gigabyte")
    XCTAssertTrue(draft.applyDraw(id: "u", op: decodeOp(#"{"k":"undo","ids":["z0"]}"#)))
    XCTAssertTrue(draft.applyDraw(id: "again", op: zigzag), "an undone op makes room")
  }
}
