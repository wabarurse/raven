import XCTest
import InkCore
@testable import InkAsk

/// What a wrong or hostile answer can do to the app: the server's text is untrusted, and ops are interpreted on the main thread.
final class HostileOpTests: XCTestCase {
  private let page = Vec2(612, 792)
  private func interpret(_ json: String) -> Result<InkOutput, DrawFailure> { OpInterpreter().interpret(decodeOp(json), pageSize: page) }

  func testExtremeGraphRangesAreRefusedNotTrappedOn() {
    for range in ["[0,5e-324]", "[-1e308,1e308]", "[1e300,1.0000001e300]", "[1,1.0000000000000002]"] {
      for (x, y) in [(range, "[0,1]"), ("[0,1]", range)] {
        guard case .failure(.invalid) = interpret(#"{"k":"graph","x":10,"y":10,"w":200,"h":100,"xRange":\#(x),"yRange":\#(y),"fns":["1"]}"#) else { XCTFail("\(x) \(y)"); continue }
      }
    }
  }

  func testAHighlightLargerThanThePageCoversOnlyThePage() {
    for json in [#"{"k":"highlight","x":-5e5,"y":100,"w":1e6,"h":2e5}"#, #"{"k":"highlight","x":300,"y":100,"w":3000,"h":200}"#] {
      guard case .success(let out) = interpret(json) else { XCTFail(json); continue }
      let box = out.bounds!
      XCTAssertTrue(box.minX >= -0.01 && box.minY >= 99.99 && box.maxX <= 612.01 && box.maxY <= 792.01, "\(json): \(box)")
      XCTAssertEqual(box.maxX, 612, accuracy: 0.01)
    }
  }

  func testTheWorstTextIsLaidOutQuickly() {
    let word = String(repeating: "i", count: 1000), emoji = String(repeating: "🙂", count: 1000)
    let marks = "a" + String(repeating: "\u{301}", count: 7000)
    for (name, text) in [("one long word", word), ("emoji", emoji), ("combining marks", marks)] {
      let start = Date()
      _ = interpret(#"{"k":"rect","x":100,"y":100,"w":24,"h":24,"text":"\#(text)","size":150}"#)
      _ = interpret(#"{"k":"text","x":600,"y":10,"size":6,"text":"\#(text)"}"#)
      let took = Date().timeIntervalSince(start)
      XCTAssertLessThan(took, 0.1, name)
    }
  }

  func testADeeplyNestedLineIsReadOnASmallStack() {
    let done = expectation(description: "read")
    let thread = Thread {
      for (open, close) in [("[", "]"), (#"{"a":"#, "}")] {
        for depth in [500, 5000] {
          let nested = String(repeating: open, count: depth) + "1" + String(repeating: close, count: depth)
          var reader = OpLineReader()
          _ = reader.feed(#"{"k":"line","x":\#(nested)}"# + "\n")
        }
      }
      done.fulfill()
    }
    thread.stackSize = 1 << 20
    thread.start()
    wait(for: [done], timeout: 20)
  }

  func testAFullStrokeLineIsReadQuickly() {
    let points = (0..<400).map { "[\($0).25,\($0 * 2).5,0.5]" }.joined(separator: ",")
    let line = #"{"k":"stroke","id":"d1","points":[\#(points)]}"# + "\n"
    let start = Date()
    for _ in 0..<50 {
      var reader = OpLineReader()
      _ = reader.feed(line)
    }
    let each = Date().timeIntervalSince(start) / 50
    XCTAssertLessThan(each, 0.004)
  }
}
