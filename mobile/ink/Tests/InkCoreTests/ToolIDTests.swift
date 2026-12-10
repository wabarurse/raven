import XCTest
@testable import InkCore

/// Tools are named by a typed identifier; a string literal still converts, the named ones are constants, and the controller's
/// Pencil shortcuts take them.
final class ToolIDTests: XCTestCase {
  final class Dummy: Tool {
    let identifier: ToolID
    var isBusy = false
    init(_ id: ToolID) { identifier = id }
    func stylusBegan(_ batch: StylusBatch) {}
    func stylusMoved(_ batch: StylusBatch) {}
    func stylusEnded(_ batch: StylusBatch) {}
    func stylusCancelled(_ reason: InterruptReason) {}
    func stylusForceUpdated(estimationIndex: Int, force: Double) {}
  }

  func testNamedIdentifiersAndLiteralsAreTheSameTool() {
    XCTAssertEqual(ToolID.pen, "pen")
    XCTAssertEqual(ToolID.eraser.rawValue, "eraser")
    XCTAssertEqual(ToolID.lasso.description, "lasso")
    XCTAssertNotEqual(ToolID.pen, ToolID.eraser)
    XCTAssertEqual(Set([ToolID.pen, "pen", ToolID("pen")]).count, 1)
  }

  func testTheControllerSwitchesByTypedIdentifiersAndAShortcutNamesItsTools() {
    let controller = ToolController(tools: [Dummy(.pen), Dummy(.eraser), Dummy(.lasso)], initial: .pen)
    XCTAssertEqual(controller.identifiers, [.eraser, .lasso, .pen])
    controller.perform(.switchEraser)
    XCTAssertEqual(controller.active.identifier, .eraser)
    controller.perform(.switchEraser)
    XCTAssertEqual(controller.active.identifier, .pen, "the second tap goes back")
    controller.perform(.switchEraser, eraser: .lasso, fallback: .pen)
    XCTAssertEqual(controller.active.identifier, .lasso, "a shortcut can name another tool")
    controller.select("nonsense")
    XCTAssertEqual(controller.active.identifier, .lasso, "an unknown tool changes nothing")
  }
}
