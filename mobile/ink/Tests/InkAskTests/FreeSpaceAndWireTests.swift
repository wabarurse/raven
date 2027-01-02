import XCTest
import InkCore
@testable import InkAsk

final class FreeSpaceAndWireTests: XCTestCase {
  // MARK: Free space

  private func assertValid(_ rects: [Rect], page: Vec2, occupied: [Rect], file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(rects.count, 5, file: file, line: line)
    for (i, r) in rects.enumerated() {
      XCTAssertTrue(r.minX >= 0 && r.minY >= 0 && r.maxX <= page.x + 1e-9 && r.maxY <= page.y + 1e-9, "\(r) outside the page", file: file, line: line)
      XCTAssertTrue(r.width >= 48 && r.height >= 48, "\(r) too small", file: file, line: line)
      for other in rects[(i + 1)...] { XCTAssertFalse(r.intersects(other), "\(r) overlaps \(other)", file: file, line: line) }
      for o in occupied { XCTAssertFalse(r.intersects(o), "\(r) covers ink \(o)", file: file, line: line) }
      if i > 0 { XCTAssertGreaterThanOrEqual(rects[i - 1].width * rects[i - 1].height, r.width * r.height, "biggest first", file: file, line: line) }
    }
  }

  func testLargestEmptyRects() {
    let page = Vec2(612, 792)
    let cases: [(String, [Rect], (([Rect]) -> Void))] = [
      ("blank page", [], { XCTAssertGreaterThan($0[0].width * $0[0].height, 0.8 * 612 * 792) }),
      ("left two thirds written on", [Rect(x: 0, y: 0, width: 400, height: 792)], { XCTAssertGreaterThan($0[0].minX, 400); XCTAssertGreaterThan($0[0].height, 700) }),
      ("a band across the middle", [Rect(x: 0, y: 300, width: 612, height: 60)], { XCTAssertTrue($0[0].maxY < 300 || $0[0].minY > 360) }),
      ("a picture in the middle", [Rect(x: 200, y: 300, width: 200, height: 200)], { XCTAssertGreaterThanOrEqual($0.count, 4) }),
      ("a full page", [Rect(x: 0, y: 0, width: 612, height: 792)], { XCTAssertTrue($0.isEmpty) }),
      ("ink everywhere in small pieces", (0..<20).flatMap { r in (0..<16).map { c in Rect(x: Double(c) * 40, y: Double(r) * 40, width: 30, height: 30) } }, { XCTAssertTrue($0.isEmpty) }),
    ]
    for (_, occupied, check) in cases {
      let found = FreeSpaceFinder.largestEmptyRects(pageSize: page, occupied: occupied)
      assertValid(found, page: page, occupied: occupied)
      check(found)
    }
    XCTAssertTrue(FreeSpaceFinder.largestEmptyRects(pageSize: Vec2(0, 0), occupied: []).isEmpty)
    XCTAssertTrue(FreeSpaceFinder.largestEmptyRects(pageSize: Vec2(.nan, 5), occupied: []).isEmpty)
    XCTAssertTrue(FreeSpaceFinder.largestEmptyRects(pageSize: page, occupied: [Rect(x: .nan, y: 0, width: 1, height: 1), Rect(x: 1e300, y: 0, width: 1e300, height: 1)]).count >= 1)
    XCTAssertEqual(FreeSpaceFinder.largestEmptyRects(pageSize: page, occupied: [Rect(x: 200, y: 300, width: 200, height: 200)], limit: 2).count, 2)
  }

  func testAPageOf3000StrokesIsCheap() {
    var generator = SplitMix(seed: 7)
    var strokes: [Stroke] = []
    for i in 0..<3000 {
      let x = Double(generator.next() % 500), y = Double(generator.next() % 700)
      let nodes = StrokeChain.smooth((0..<41).map { StrokeNode(x: Float(x + Double($0) * 0.4 + Double(generator.next() % 5)), y: Float(y + Double($0 % 7)), r: 1) })
      strokes.append(Stroke(id: StrokeID(UInt64(i + 1)), color: InkColor(hex: 0), nodes: nodes))
    }
    let start = Date()
    let occupied = FreeSpaceFinder.occupiedRects(of: strokes)
    let found = FreeSpaceFinder.largestEmptyRects(pageSize: Vec2(612, 792), occupied: occupied)
    let elapsed = Date().timeIntervalSince(start)
    XCTAssertLessThan(elapsed, 0.5, "\(occupied.count) boxes took \(elapsed) s")
    assertValid(found, page: Vec2(612, 792), occupied: occupied)
  }

  // MARK: The stream's lines

  func testTheSplitterCutsOnBytes() {
    var s = NDJSONSplitter()
    XCTAssertEqual(s.feed(Data("{\"a\":1}\r\n{\"b\"".utf8)).map { String(decoding: $0, as: UTF8.self) }, ["{\"a\":1}"])
    XCTAssertEqual(s.feed(Data(":2}\n\n\n{\"c\":3}".utf8)).map { String(decoding: $0, as: UTF8.self) }, ["{\"b\":2}"])
    XCTAssertEqual(s.finish().map { String(decoding: $0, as: UTF8.self) }, "{\"c\":3}")
    XCTAssertNil(s.finish())
    var tiny = NDJSONSplitter(maximumLineLength: 10)
    let lines = tiny.feed(Data("ok\n0123456789abcdef\nfine\n0123".utf8))
    XCTAssertEqual(lines.map { String(decoding: $0, as: UTF8.self) }, ["ok", "fine"])
    var bad = NDJSONSplitter()
    XCTAssertEqual(bad.feed(Data([0xFF, 0xFE, 0x0A, 0xE2, 0x82, 0x0A])).count, 2, "invalid UTF-8 is still a line; the decoder refuses it")
  }

  func testTheAnswerStreamReadsEvents() {
    let content = { (text: String, reason: String) in #"data: {"choices":[{"index":0,"delta":{"content":"\#(text)"},"finish_reason":\#(reason)}]}"# }
    let cases: [(name: String, line: String, items: [AnswerStream.Item])] = [
      ("content", content("hi", "null"), [.content("hi")]),
      ("no space after the colon", #"data:{"choices":[{"delta":{"content":"x"}}]}"#, [.content("x")]),
      ("finish", content("", #""stop""#), [.finished]),
      ("bubble", #"data: {"raven":{"bubble":{"name":"sage","desc":"draws"}},"choices":[{"delta":{"role":"assistant"},"finish_reason":null}]}"#, [.bubble(name: "sage", description: "draws")]),
      ("bubble without a description", #"data: {"raven":{"bubble":{"name":"sage"}}}"#, [.bubble(name: "sage", description: nil)]),
      ("done", "data: [DONE]", [.done]),
      ("an error object", #"data: {"error":{"message":"boom","type":"server_error"}}"#, [.error("boom")]),
      ("an error string", #"data: {"error":"plain"}"#, [.error("plain")]),
      ("no error", #"data: {"error":null,"choices":[{"delta":{"content":"x"}}]}"#, [.content("x")]),
      ("a heartbeat", ": keep-alive", []),
      ("another field", "event: ping", []),
      ("not json", "data: not json", []),
      ("nothing known", "data: {}", []),
      ("no choices", #"data: {"choices":[]}"#, []),
    ]
    for item in cases {
      var stream = AnswerStream()
      XCTAssertEqual(stream.feed(Data((item.line + "\n").utf8)), item.items, item.name)
    }
    var stream = AnswerStream()
    XCTAssertEqual(stream.feed(Data([0xFF, 0xFE, 0x0A])), [], "invalid UTF-8 is skipped")
  }

  func testTheAnswersTextIsReadAsLinesWhateverIsAroundThem() {
    let op = OpLineReader.Line.op(id: nil, decodeOp(smallLine))
    let endless = String(repeating: "x", count: 200_000)
    let cases: [(name: String, pieces: [String], lines: [OpLineReader.Line])] = [
      ("windows line ends", [smallLine + "\r\n" + smallLine + "\r\n"], [op, op]),
      ("cut between \\r and \\n", [smallLine + "\r", "\n" + smallLine + "\n"], [op, op]),
      ("fenced by the model", ["```json\n" + smallLine + "\n```\n"], [op]),
      ("an endless line, then an op", Array(repeating: endless, count: 5) + ["\n" + smallLine + "\n"], [op]),
      ("no newline at the end", [smallLine], [op]),
    ]
    for item in cases {
      var reader = OpLineReader()
      XCTAssertEqual(item.pieces.flatMap { reader.feed($0) } + reader.finish(), item.lines, item.name)
    }
  }
}
