import XCTest
@testable import InkCore

/// Handlers have an explicit z rank: a tap and a loop treat the kinds in z order whatever order they were registered in.
final class ItemZRankTests: XCTestCase {
  /// A kind that claims everything it is asked about, at a rank of the test's choosing.
  struct Claiming: PageItemHandler {
    let kind: PageItemKind
    let zRank: ZRank
    let page: PageID
    func items(inside mask: LassoMask, on page: PageID, pageSize: Vec2, content: PageContent) -> PageItemSet? { Set_(kind: kind, page: page) }
    func item(at point: Vec2, reach: Double, on page: PageID, pageSize: Vec2, content: PageContent) -> PageItemSet? { Set_(kind: kind, page: page) }
    func decodeClipItem(_ data: Data) throws -> ClipItem { throw ClipboardArchive.Failure.corrupt("test") }
  }

  final class Set_: PageItemSet {
    let kind: PageItemKind
    let page: PageID
    init(kind: PageItemKind, page: PageID) { self.kind = kind; self.page = page }
    var count: Int { 1 }
    var rawIDs: Set<UInt64> { [] }
    var smallestScale: Double { 1 }
    var bounds: Rect { Rect(x: 0, y: 0, width: 1, height: 1) }
    func relocated(by t: Similarity2D, onto target: PageID, content: PageContent) -> Relocation? { nil }
    func removal(content: PageContent) -> Command? { nil }
    func clipItem() -> ClipItem { fatalError("not used") }
  }

  private let page = PageID()
  private let content = NotebookContent(strokes: StrokeStore())

  private func kinds(_ registry: PageItemRegistry) -> [String] { registry.handlers.map { $0.kind.rawValue } }

  func testTheOrderFollowsTheRanksNotTheRegistration() {
    let low = Claiming(kind: "images", zRank: .images, page: page)
    let first = PageItemRegistry(handlers: [StrokeItemHandler()])
    first.register(low)   // registered AFTER the strokes
    XCTAssertEqual(kinds(first), ["images", "strokes"])
    let second = PageItemRegistry(handlers: [low, StrokeItemHandler()])
    XCTAssertEqual(kinds(second), ["images", "strokes"])
    let third = PageItemRegistry(handlers: [StrokeItemHandler(), low])
    XCTAssertEqual(kinds(third), ["images", "strokes"])
  }

  func testATapAsksTheTopmostKindFirst() {
    let registry = PageItemRegistry(handlers: [StrokeItemHandler()])
    registry.register(Claiming(kind: "images", zRank: .images, page: page))
    // There is no stroke under the point, so the lower kind answers.
    XCTAssertEqual(registry.item(at: Vec2(10, 10), reach: 4, on: page, pageSize: Vec2(100, 100), content: content)?.kind, "images")
    // A kind above the strokes would win even if registered first.
    let above = PageItemRegistry(handlers: [Claiming(kind: "stickers", zRank: ZRank(300), page: page), StrokeItemHandler()])
    XCTAssertEqual(above.item(at: Vec2(10, 10), reach: 4, on: page, pageSize: Vec2(100, 100), content: content)?.kind, "stickers")
  }

  func testAStrokeUnderThePointBeatsAnImageUnderIt() throws {
    let store = StrokeStore()
    let ink = NotebookContent(strokes: store)
    store.append(Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(Vec2(10, 50), radius: 2), to: StrokeNode(Vec2(90, 50), radius: 2))), to: page)
    let registry = PageItemRegistry(handlers: [Claiming(kind: "images", zRank: .images, page: page)])
    registry.register(StrokeItemHandler())
    let hit = try XCTUnwrap(registry.item(at: Vec2(50, 50), reach: 4, on: page, pageSize: Vec2(100, 100), content: ink))
    XCTAssertEqual(hit.kind, .strokes)
  }

  func testALoopListsTheKindsBottomUp() {
    let registry = PageItemRegistry(handlers: [StrokeItemHandler()])
    registry.register(Claiming(kind: "images", zRank: .images, page: page))
    let sets = registry.items(inside: LassoMask(loop: []), on: page, pageSize: Vec2(100, 100), content: content)
    XCTAssertEqual(sets.map { $0.kind.rawValue }, ["images"], "strokes has nothing on this page")
  }

  func testEqualRanksKeepTheirGivenOrder() {
    let a = Claiming(kind: "a", zRank: 5, page: page), b = Claiming(kind: "b", zRank: 5, page: page)
    XCTAssertEqual(kinds(PageItemRegistry(handlers: [a, b])), ["a", "b"])
    XCTAssertEqual(kinds(PageItemRegistry(handlers: [b, a])), ["b", "a"])
  }
}
