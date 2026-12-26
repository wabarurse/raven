import XCTest
import UIKit

/// A pasted copy is selected like a lassoed area, so one finger drags it right away, whichever tool was in hand when it was pasted, and
/// the original stays where it was. (The simulator has no Pencil: the Pencil's side of this is `LassoToolTests` in the engine.)
final class PasteDragTests: InkTestCase {
  static let flags = ["-RAVENINK_PENCIL_ONLY", "0", "-RAVENINK_TOOL", "lasso"]

  override func setUp() {
    super.setUp()
    panWithTwoFingers = true
  }

  // MARK: Helpers

  func path(_ points: [CGPoint], over duration: TimeInterval) -> MultiTouch.Finger {
    var f = MultiTouch.Finger(start: points[0], lift: 0)
    let step = duration / Double(max(points.count - 1, 1))
    for p in points.dropFirst() { f.move(to: p, over: step) }
    return f
  }

  func rectangle(_ r: CGRect, perSide: Int = 8) -> [CGPoint] {
    let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    var out: [CGPoint] = []
    for i in 0..<4 {
      let a = corners[i], b = corners[(i + 1) % 4]
      for k in 0..<perSide { let t = CGFloat(k) / CGFloat(perSide); out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
    }
    out.append(corners[0])
    return out
  }

  func currentReadout() -> Readout? { Readout(app.staticTexts["ink-readout"].label) }

  func tap(_ p: CGPoint) {
    var f = MultiTouch.Finger(start: p, lift: 0)
    f.hold(until: 0.08)
    MultiTouch.perform([f], settle: 0.5)
  }

  func hold(_ p: CGPoint, for seconds: TimeInterval = 1.2) {
    var f = MultiTouch.Finger(start: p, lift: 0)
    f.hold(until: seconds)
    MultiTouch.perform([f], settle: 0.6)
  }

  /// A finger loop round `rect` (view points), then waits for the selection.
  @discardableResult
  func lasso(_ rect: CGRect) throws -> Readout {
    MultiTouch.perform([path(rectangle(rect), over: 1.6)], settle: 0.8)
    return try readout(where: { $0.selected > 0 && !$0.selLifted && !$0.loopUp }, "the loop selected something")
  }

  /// Page rect (page units, page 1) on the glass.
  func glass(_ r: Readout, _ rect: CGRect) -> CGRect {
    let a = r.viewPoint(of: CGPoint(x: rect.minX, y: Self.pageTop + rect.minY))
    return CGRect(x: a.x, y: a.y, width: rect.width * r.zoom, height: rect.height * r.zoom)
  }

  func clearOfToolbar(_ rect: CGRect, _ r: Readout) -> CGRect {
    let lowest = r.pagePoint(under: CGPoint(x: 0, y: r.origin.y + 16)).y - Self.pageTop
    return rect.offsetBy(dx: 0, dy: max(0, lowest - rect.minY))
  }

  func choose(_ tool: String) throws {
    if tool != "lasso" { app.buttons["\(tool)-button"].tap() }
    _ = try readout(where: { $0.tool == tool }, "the \(tool) is in hand")
  }

  /// Lasso part of a filled page, Copy, tap empty paper, put `tool` in hand (with "Pencil only" on, the app is started again with it, the
  /// clipboard stays), hold on empty paper low on the page and Paste. Returns the readout with the pasted copy selected, and the original
  /// area (view points).
  func copyAndPaste(tool: String, pencilOnly: Bool) throws -> (pasted: Readout, original: CGRect) {
    let r0 = try launch(extra: Self.flags + ["-RAVENINK_STROKES", "600"])
    let originalInPage = clearOfToolbar(CGRect(x: 40, y: 60, width: 300, height: 260), r0)
    let original = glass(r0, originalInPage)
    var r = try lasso(original)
    let b = try XCTUnwrap(r.selViewBox)
    tap(CGPoint(x: b.midX, y: min(max(b.midY, r.origin.y + 16), b.maxY - 8)))
    r = try readout(where: { $0.menuUp && $0.selected > 0 }, "a tap inside the area brought the menu up")
    tapMenuEntry("Copy")
    r = try readout(where: { $0.clipboardHasInk && !$0.menuUp }, "copied")
    let n = r.selected
    var total = r.strokes
    if pencilOnly {
      app.terminate()
      r = try launch(extra: ["-RAVENINK_PENCIL_ONLY", "1", "-RAVENINK_TOOL", tool, "-RAVENINK_STROKES", "600"])
      total = r.strokes
      XCTAssertEqual(r.tool, tool)
    } else {
      let empty = r.viewPoint(of: CGPoint(x: 5, y: Self.pageTop + 5))
      tap(CGPoint(x: empty.x, y: max(empty.y, r.origin.y + 30)))   // outside the selection: it goes
      r = try readout(where: { $0.selected == 0 }, "deselected")
      try choose(tool)
    }
    let target = r.viewPoint(of: CGPoint(x: 180, y: Self.pageTop + 600))
    hold(target)
    r = try readout(where: { $0.pasteOffered && $0.menuUp }, "paste offered by the hold")
    tapMenuEntry("Paste")
    let pasted = try readout(where: { $0.strokes == total + n && $0.selected == n }, "pasted")
    XCTAssertEqual(pasted.undo, 1, "the paste")
    return (pasted, original)
  }

  // MARK: The matrix

  /// Paste with `tool` in hand, then drag from the middle of the pasted box. The copy follows the finger and nothing is drawn.
  func dragRightAfterPaste(tool: String, pencilOnly: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
    let (pasted, original) = try copyAndPaste(tool: tool, pencilOnly: pencilOnly)
    let box = try XCTUnwrap(pasted.selViewBox)
    let start = CGPoint(x: box.midX, y: box.midY)
    let delta = CGVector(dx: 60, dy: -140)
    var f = MultiTouch.Finger(start: start, lift: 0)
    f.move(to: CGPoint(x: start.x + delta.dx, y: start.y + delta.dy), over: 0.8)
    f.hold(until: 1.8)
    var during: Readout?
    MultiTouch.perform([f], settle: 0.5, during: [(1.4, { during = self.currentReadout() })])
    XCTAssertEqual(during?.selLifted, true, "the pasted copy is lifted while the finger drags it (\(during?.raw ?? "no readout"))", file: file, line: line)
    let after = try readout(where: { $0.drops == 1 && !$0.selLifted && $0.selected == pasted.selected }, "the drop was committed")
    XCTAssertEqual(after.strokes, pasted.strokes, "nothing was drawn by the drag", file: file, line: line)
    XCTAssertEqual(after.undo, 2, "the paste, then ONE step for the move", file: file, line: line)
    XCTAssertEqual(after.selViewBox?.minX ?? 0, Double(box.minX + delta.dx), accuracy: 6, "the copy landed where the finger left it", file: file, line: line)
    XCTAssertEqual(after.selViewBox?.minY ?? 0, Double(box.minY + delta.dy), accuracy: 6, file: file, line: line)
    if !pencilOnly {
      // The original is still where it was: a loop round it holds exactly what it held (the copy has left the place it was pasted at).
      tap(CGPoint(x: original.minX - 4, y: original.maxY + 40))
      _ = try readout(where: { $0.selected == 0 }, "deselected")
      let again = try lasso(original)
      XCTAssertEqual(again.selected, pasted.selected, "the original is where it was", file: file, line: line)
    }
    // One undo reverts the move only.
    app.buttons["undo-button"].tap()
    let undone = try readout(where: { $0.undo == 1 }, "the move undone")
    XCTAssertEqual(undone.strokes, pasted.strokes, file: file, line: line)
  }

  func testDragRightAfterPasteWithTheLassoInHand() throws { try dragRightAfterPaste(tool: "lasso", pencilOnly: false) }
  func testDragRightAfterPasteWithTheLassoInHandAndPencilOnly() throws { try dragRightAfterPaste(tool: "lasso", pencilOnly: true) }
  func testDragRightAfterPasteWithThePenInHandAndPencilOnly() throws { try dragRightAfterPaste(tool: "pen", pencilOnly: true) }
  func testDragRightAfterPasteWithTheEraserInHandAndPencilOnly() throws { try dragRightAfterPaste(tool: "eraser", pencilOnly: true) }
}
