import XCTest
import InkCore
@testable import InkAsk

/// The card as plain values and arithmetic: where it goes, where its line runs, how tall it is, what the prompt's example lines draw on it.
final class AskCardTests: XCTestCase {
  private let letter = Vec2(612, 792)
  private let cardSize = Vec2(360, 120)

  private func inkBox(_ draft: DraftDrawing) -> Rect? {
    var box: Rect?
    for bounds in draft.ops.flatMap(\.strokes).compactMap(\.bounds) { box = box.map { $0.union(bounds) } ?? bounds }
    return box
  }

  func testWhereANewCardGoes() {
    let cases: [(name: String, anchor: Rect, others: [Rect], side: AskCardPlacer.Side, origin: Vec2?)] = [
      ("room on the right", Rect(x: 20, y: 200, width: 150, height: 80), [], .right, Vec2(194, 200)),
      ("no room on the right, room on the left", Rect(x: 400, y: 200, width: 150, height: 80), [], .left, Vec2(16, 200)),
      ("no room on either side: below, centred on the area", Rect(x: 150, y: 200, width: 300, height: 80), [], .below, Vec2(120, 304)),
      ("a wide area: below, kept on the page", Rect(x: 10, y: 100, width: 600, height: 60), [], .below, Vec2(130, 184)),
      ("the right is taken by another card: below it", Rect(x: 20, y: 200, width: 150, height: 80), [Rect(x: 194, y: 180, width: 360, height: 200)], .below, nil),
      ("the left is taken by another card: below it", Rect(x: 400, y: 200, width: 150, height: 80), [Rect(x: 16, y: 180, width: 360, height: 200)], .below, nil),
      ("a lasso at the very top keeps the card on the page", Rect(x: 20, y: -30, width: 100, height: 40), [], .right, Vec2(144, 8)),
    ]
    for item in cases {
      let placed = AskCardPlacer.place(anchor: item.anchor, page: letter, size: cardSize, others: item.others)
      XCTAssertEqual(placed.side, item.side, item.name)
      if let origin = item.origin { XCTAssertEqual(placed.origin, origin, item.name) }
      let rect = Rect(origin: placed.origin, size: cardSize)
      for other in item.others { XCTAssertFalse(rect.intersects(other), "\(item.name): on top of a card") }
      if placed.side != .below { XCTAssertTrue(placed.origin.x >= 8 && rect.maxX <= letter.x - 8, "\(item.name): off the page's sides") }
    }
  }

  func testTheLineRunsFromADotAtTheAreaToTheNearestEdgeOfTheCard() {
    let area = Rect(x: 100, y: 200, width: 100, height: 60)
    let cases: [(name: String, card: Rect, dot: Vec2, end: Vec2)] = [
      ("card on the right", Rect(x: 240, y: 180, width: 360, height: 200), Vec2(200, 230), Vec2(240, 230)),
      ("card on the left, its top below the dot", Rect(x: -300, y: 260, width: 360, height: 200), Vec2(100, 230), Vec2(60, 260)),
      ("card below", Rect(x: 60, y: 300, width: 360, height: 200), Vec2(150, 260), Vec2(150, 300)),
      ("card above", Rect(x: 60, y: -300, width: 360, height: 200), Vec2(150, 200), Vec2(150, -100)),
    ]
    for item in cases {
      let ends = AskCardConnector.endpoints(anchor: area, card: item.card)
      XCTAssertEqual(ends.dot, item.dot, item.name)
      XCTAssertEqual(ends.end, item.end, item.name)
    }
  }

  func testTheCardsHeightFollowsItsInk() {
    let cases: [(inkBottom: Double, height: Double)] = [(0, 96), (40, 96), (100, 116), (5990, 6000), (9000, 6000), (-5, 96)]
    for item in cases { XCTAssertEqual(AskCardMetrics.height(inkBottom: item.inkBottom), item.height, "ink down to \(item.inkBottom)") }
    let record = AskCardRecord(page: PageID(), anchor: Rect(x: 0, y: 0, width: 10, height: 10), origin: Vec2(50, 60), scale: 9)
    XCTAssertEqual(record.scale, 2.4, "the corner resize has limits")
    XCTAssertEqual(record.frame(height: 100), Rect(x: 50, y: 60, width: 864, height: 240), "the drawing area on the page at its scale")
    let fresh = AskCardRecord(page: PageID(), anchor: Rect(x: 0, y: 0, width: 10, height: 10), origin: .zero)
    XCTAssertEqual(fresh.scale, AskCardMetrics.defaultScale)
    XCTAssertEqual(fresh.frame(height: 100).size, Vec2(270, 75), "a new card is shown at 0.75: 270 units wide, the ops still in 360")
    XCTAssertEqual(AskCardMetrics.width, 360, "the wire does not change with the display scale")
  }

  func testAnAnswerThatIsReceivedIsDrawnAgainTheSameWay() {
    let answer = [smallLine, #"{"k":"say","text":"that is it"}"#, #"{"id":"x","k":"rect","x":20,"y":20,"w":80,"h":40}"#, "```", "{cut"].joined(separator: "\n") + "\n"
    let live = DraftDrawing(notebook: notebook), again = DraftDrawing(notebook: notebook)
    let said = AskAnswerReplay.apply(answer, to: again)
    XCTAssertEqual(said, "that is it")
    XCTAssertEqual(again.ops.map(\.id), ["o1", "x"], "an op without an id is numbered like a live one")
    XCTAssertTrue(live.applyDraw(id: "o1", op: decodeOp(smallLine)))
    XCTAssertEqual(again.ops[0].strokes, live.ops[0].strokes)
    XCTAssertNil(AskAnswerReplay.apply("", to: DraftDrawing(notebook: notebook)))
  }

  /// The example lines of the drawing prompt (v5): every one must draw, inside the card and clear of its 16-unit margins.
  func testTheExamplesOfThePromptAllDrawInsideTheMargins() {
    let lines = [
      #"{"k":"text","x":16,"y":50,"size":20,"text":"2x = 8"}"#,
      #"{"k":"line","from":[16,50],"to":[120,50]}"#,
      #"{"k":"arrow","from":[16,50],"to":[120,50]}"#,
      #"{"k":"rect","x":16,"y":50,"w":120,"h":38,"size":20,"text":"grass"}"#,
      #"{"k":"ellipse","x":16,"y":50,"w":40,"h":40,"size":20,"text":"8"}"#,
      #"{"k":"diamond","x":16,"y":50,"w":150,"h":80,"size":18,"text":"ready?"}"#,
      #"{"k":"curve","points":[[16,50],[50,30],[90,60]]}"#,
      #"{"k":"stroke","points":[[16,62],[21,60],[28,74],[38,46],[106,46]]}"#,
      #"{"k":"graph","x":30,"y":50,"w":300,"h":180,"xRange":[-3,3],"yRange":[-2,2],"fns":["sin(2x)"]}"#,
      #"{"k":"highlight","x":16,"y":50,"w":90,"h":24}"#,
      #"{"k":"rect","x":16,"y":16,"w":84,"h":38,"size":20,"text":"grass"}"#,
      #"{"k":"arrow","from":[104,35],"to":[134,35]}"#,
      #"{"k":"rect","x":138,"y":16,"w":84,"h":38,"size":20,"text":"rabbit"}"#,
      #"{"k":"arrow","from":[226,35],"to":[256,35]}"#,
      #"{"k":"rect","x":260,"y":16,"w":84,"h":38,"size":20,"text":"fox"}"#,
      #"{"k":"text","x":180,"y":66,"size":18,"text":"→ means: is eaten by","align":"center"}"#,
      #"{"k":"text","x":16,"y":106,"size":20,"text":"x³ → 3x²"}"#,
      #"{"k":"text","x":16,"y":136,"size":20,"text":"2x → 2"}"#,
      #"{"k":"rect","x":16,"y":172,"w":174,"h":38,"size":20,"text":"f'(x) = 3x² + 2"}"#,
    ]
    XCTAssertEqual(lines.count, 19)
    for (index, json) in lines.enumerated() {
      let fresh = DraftDrawing(notebook: notebook)
      XCTAssertTrue(fresh.applyDraw(id: "e\(index)", op: decodeOp(json)), json)
      let box = inkBox(fresh)
      guard let box else { XCTFail(json); continue }
      XCTAssertGreaterThanOrEqual(box.minX, 16 - 2, json)
      XCTAssertLessThanOrEqual(box.maxX, 344 + 2, json)
    }
  }

  func testTextKeepsItsMarginAtTheCardsRightEdge() {
    let long = "the quick brown fox jumps over the lazy dog, and then some more words to wrap"
    let cases: [(name: String, json: String)] = [
      ("no maxWidth", #"{"k":"text","x":16,"y":20,"size":20,"text":"\#(long)"}"#),
      ("an x near the right edge wraps earlier", #"{"k":"text","x":200,"y":20,"size":20,"text":"\#(long)"}"#),
      ("a maxWidth that reaches past the margin is cut", #"{"k":"text","x":100,"y":20,"size":20,"maxWidth":400,"text":"\#(long)"}"#),
      ("centred", #"{"k":"text","x":180,"y":20,"size":20,"align":"center","text":"\#(long)"}"#),
      ("centred near the edge", #"{"k":"text","x":300,"y":20,"size":18,"align":"center","text":"\#(long)"}"#),
    ]
    for item in cases {
      let fresh = DraftDrawing(notebook: notebook)
      XCTAssertTrue(fresh.applyDraw(id: "t", op: decodeOp(item.json)), item.name)
      let box = inkBox(fresh)
      XCTAssertLessThanOrEqual(box?.maxX ?? 999, 344 + 1.5, item.name)
      XCTAssertGreaterThanOrEqual(box?.minX ?? -999, 0, item.name)
      XCTAssertGreaterThan(box?.height ?? 0, 30, "\(item.name): on several lines")
    }
  }
}
