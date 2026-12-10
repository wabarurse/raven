import XCTest
@testable import InkCore

/// A lifted selection hides what it lifted per kind of item: each kind's layer reads its own set, and a kind with nothing selected
/// hides nothing.
final class HiddenPerKindTests: XCTestCase {
  /// A set of some other kind: only its kind and ids matter here.
  final class FakeSet: PageItemSet {
    let kind: PageItemKind
    let page: PageID
    let rawIDs: Set<UInt64>
    init(kind: PageItemKind, page: PageID, ids: Set<UInt64>) { self.kind = kind; self.page = page; rawIDs = ids }
    var count: Int { rawIDs.count }
    var smallestScale: Double { 1 }
    var bounds: Rect { Rect(x: 0, y: 0, width: 10, height: 10) }
    func relocated(by t: Similarity2D, onto target: PageID, content: PageContent) -> Relocation? { nil }
    func removal(content: PageContent) -> Command? { nil }
    func clipItem() -> ClipItem { fatalError("not used") }
  }

  private func strokeSet(_ page: PageID, ids: [UInt64]) -> StrokeSet {
    StrokeSet(page: page, strokes: ids.map { Stroke(id: StrokeID($0), color: InkColor(hex: 0), nodes: [StrokeNode(Vec2(1, 1), radius: 1)]) })
  }

  func testTheLiftHidesEachKindsIdsUnderItsKind() throws {
    let page = PageID(), other = PageID()
    let state = SelectionState()
    state.select(Selection(page: page, sets: [FakeSet(kind: "images", page: page, ids: [7, 8]), strokeSet(page, ids: [1, 2, 3])]))
    XCTAssertTrue(state.hidden(.strokes, on: page).isEmpty, "shown in place hides nothing")
    state.lift()
    XCTAssertEqual(state.hidden(.strokes, on: page), [1, 2, 3])
    XCTAssertEqual(state.hidden("images", on: page), [7, 8])
    XCTAssertEqual(state.hidden(on: page), [StrokeID(1), StrokeID(2), StrokeID(3)], "the stroke-typed view is the strokes' set")
    XCTAssertTrue(state.hidden("images", on: other).isEmpty, "only the page the selection is on hides anything")
    XCTAssertTrue(state.hidden("stickers", on: page).isEmpty, "a kind that is not selected hides nothing")
  }

  func testASelectionOfOneKindLeavesTheOtherKindsAlone() {
    let page = PageID()
    let state = SelectionState()
    state.select(Selection(page: page, sets: [FakeSet(kind: "images", page: page, ids: [4])]))
    state.lift()
    XCTAssertEqual(state.hidden("images", on: page), [4])
    XCTAssertTrue(state.hidden(.strokes, on: page).isEmpty)
  }

  func testSelectingAgainOrDroppingPutsEverythingBackAndCountsTheChange() {
    let page = PageID()
    let state = SelectionState()
    let selection = Selection(page: page, sets: [FakeSet(kind: "images", page: page, ids: [4]), strokeSet(page, ids: [9])])
    state.select(selection)
    let before = state.hiddenRevision
    state.lift()
    XCTAssertEqual(state.hiddenRevision, before + 1)
    state.select(selection)
    XCTAssertTrue(state.hidden("images", on: page).isEmpty)
    XCTAssertTrue(state.hidden(.strokes, on: page).isEmpty)
    XCTAssertEqual(state.hiddenRevision, before + 2, "un-hiding is a change page draw lists follow")
    XCTAssertFalse(state.isLifted)
  }
}
