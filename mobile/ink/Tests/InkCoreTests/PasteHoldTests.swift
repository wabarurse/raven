import XCTest
import simd
@testable import InkCore

/// When a held finger offers "paste": one finger the arbiter lets act, any tool that is not busy drawing or erasing, never while a selection is up,
/// never from a palm or while the Pencil is down, only with ink on the clipboard.
final class PasteHoldTests: XCTestCase {
  func allows(_ arbiter: TouchArbiter, at time: TimeInterval = 10, tool: ToolID = .pen, busy: Bool = false, selectionUp: Bool = false, ink: Bool = true) -> Bool {
    PasteHold.allows(arbiter: arbiter, at: time, tool: tool, toolBusy: busy, selectionUp: selectionUp, clipboardHasInk: ink)
  }

  func testAFingerHoldOffersPasteInEveryToolWhenNothingIsBeingDrawn() {
    let arbiter = TouchArbiter(pencilOnly: true)
    arbiter.fingerBegan(1, majorRadius: 12, at: 9.4, position: Vec2(100, 100))
    for tool in [ToolID.pen, .eraser, .lasso] { XCTAssertTrue(allows(arbiter, tool: tool), "\(tool)") }
    XCTAssertFalse(allows(arbiter, ink: false), "nothing to paste")
    XCTAssertFalse(allows(arbiter, selectionUp: true), "with a selection up a hold (on it, or a thumb resting elsewhere) offers nothing")
  }

  func testNoHoldWhileAStrokeOrAnEraseIsInProgressExceptTheLassosLoop() {
    let arbiter = TouchArbiter(pencilOnly: false)   // a finger draws: its touch is the tool's
    arbiter.fingerBegan(1, majorRadius: 12, at: 9.4)
    XCTAssertFalse(allows(arbiter, tool: .pen, busy: true), "a stroke is being drawn")
    XCTAssertFalse(allows(arbiter, tool: .eraser, busy: true), "an erase is under way")
    XCTAssertTrue(allows(arbiter, tool: .lasso, busy: true), "the lasso's loop that has not gone anywhere")
    XCTAssertTrue(allows(arbiter, tool: .pen, busy: false))
  }

  func testNeverFromAPalmASecondFingerOrWithThePencilDown() {
    let palm = TouchArbiter(pencilOnly: true)
    palm.fingerBegan(1, majorRadius: 55, at: 9.4)
    XCTAssertFalse(allows(palm), "a palm (radius 55) is not a hold")

    let pinch = TouchArbiter(pencilOnly: true)
    pinch.fingerBegan(1, majorRadius: 12, at: 9.4)
    pinch.fingerBegan(2, majorRadius: 12, at: 9.45)
    XCTAssertFalse(allows(pinch), "two fingers are a pinch, not a hold")

    let pencil = TouchArbiter(pencilOnly: true)
    pencil.pencilBegan(7, at: 9.0)
    pencil.fingerBegan(1, majorRadius: 12, at: 9.4)
    XCTAssertFalse(allows(pencil), "a finger beside the Pencil is held by the arbiter")
    pencil.pencilEnded(7, at: 9.6)
    XCTAssertFalse(allows(pencil, at: 9.7), "and for its grace after")
    let later = TouchArbiter(pencilOnly: true)
    later.pencilBegan(7, at: 1)
    later.pencilEnded(7, at: 2)
    later.fingerBegan(1, majorRadius: 12, at: 9.4)
    XCTAssertTrue(allows(later), "the Pencil is long gone")
  }

  func testTheHoldGoesAwayWhenTheFingerTravelsMoreThanTenPoints() {
    XCTAssertEqual(PasteHold.duration, 0.5)
    XCTAssertFalse(PasteHold.hasMoved(from: Vec2(100, 100), to: Vec2(106, 108)), "exactly 10 is not past it")
    XCTAssertTrue(PasteHold.hasMoved(from: Vec2(100, 100), to: Vec2(107, 108)))
  }
}
