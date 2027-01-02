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
    for (name, occupied, check) in cases {
      let found = FreeSpaceFinder.largestEmptyRects(pageSize: page, occupied: occupied)
      assertValid(found, page: page, occupied: occupied)
      check(found)
      _ = name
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
    XCTAssertEqual(tiny.droppedLines, 1)
    var bad = NDJSONSplitter()
    XCTAssertEqual(bad.feed(Data([0xFF, 0xFE, 0x0A, 0xE2, 0x82, 0x0A])).count, 2, "invalid UTF-8 is still a line; the decoder refuses it")
    XCTAssertNil(AskLine.parse(Data([0xFF, 0xFE])))
  }

  func testLinesDecode() {
    let cases: [(String, Int?, AskLine.Payload)] = [
      (#"{"n":1,"t":"queued","ahead":3}"#, 1, .queued(ahead: 3)),
      (#"{"n":2,"t":"start"}"#, 2, .start),
      (#"{"n":3,"t":"text","text":"hi"}"#, 3, .text("hi")),
      (#"{"n":4,"t":"need","id":"n1","kind":"overview","pages":[1,2,"3"],"width":900}"#, 4, .need(NeedRequest(id: "n1", kind: .overview, pages: [1, 2, 3], width: 900))),
      (#"{"n":5,"t":"need","id":"n2","pages":[2]}"#, 5, .need(NeedRequest(id: "n2", kind: .page, pages: [2], width: 1200))),
      (#"{"n":6,"t":"done"}"#, 6, .done(cancelled: false)),
      (#"{"n":7,"t":"done","cancelled":true}"#, 7, .done(cancelled: true)),
      (#"{"n":8,"t":"error","message":"x"}"#, 8, .error(message: "x")),
      (#"{"t":"ping"}"#, nil, .ping),
      (#"{"n":"9","t":"start"}"#, 9, .start),
      (#"{"n":10,"t":"text"}"#, 10, .unknown),
      (#"{"n":11,"t":"draw","id":"a"}"#, 11, .unknown),
      (#"{"n":12,"t":7}"#, 12, .unknown),
    ]
    for (json, n, payload) in cases {
      let line = AskLine.parse(Data(json.utf8))
      XCTAssertEqual(line?.n, n, json)
      XCTAssertEqual(line?.payload, payload, json)
    }
  }

  func testTheRequestAndTheResultsAreWrittenAsTheContractSays() throws {
    var request = makeRequest()
    request.free = Array(repeating: WireRect(x: 1, y: 2, w: 3, h: 4), count: 9)
    let json = try XCTUnwrap(JSONValue.parse(try JSONEncoder().encode(AskRequest(id: request.id, question: request.question, notebook: request.notebook, page: request.page, selection: request.selection, free: request.free, ink: request.ink))))
    XCTAssertEqual(json["v"]?.int, 1)
    XCTAssertEqual(json["id"]?.string, "ask-1")
    XCTAssertEqual(json["page"]?["number"]?.int, 2)
    XCTAssertEqual(json["page"]?["width"]?.double, 612)
    XCTAssertEqual(json["notebook"]?["title"]?.string, "Physics")
    XCTAssertEqual(json["free"]?.array?.count, 5, "at most 5")
    XCTAssertEqual(json["selection"]?["png"]?.string.flatMap { Data(base64Encoded: $0) }, pngStub())
    XCTAssertEqual(json["selection"]?["pixelsPerUnit"]?.double, 2)
    XCTAssertEqual(json["ink"]?["color"]?.string, "1F6FEB")

    let ok = try JSONEncoder().encode(DrawResult.drawn(id: "d1", bounds: WireRect(x: 1, y: 2, w: 3, h: 4)))
    XCTAssertEqual(JSONValue.parse(ok), .object(["id": .string("d1"), "ok": .bool(true), "bounds": .object(["x": .number(1), "y": .number(2), "w": .number(3), "h": .number(4)])]))
    let failed = try JSONEncoder().encode(DrawResult.failed(id: "d2", .unsupported))
    XCTAssertEqual(JSONValue.parse(failed), .object(["id": .string("d2"), "ok": .bool(false), "error": .string("unsupported")]))
  }
}

private struct SplitMix {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E3779B97F4A7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
    z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
    return z ^ (z >> 31)
  }
}
