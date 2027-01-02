import XCTest
import InkCore
@testable import InkAsk

final class WireTests: XCTestCase {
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
