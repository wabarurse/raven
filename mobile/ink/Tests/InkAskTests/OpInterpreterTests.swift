import XCTest
import InkCore
@testable import InkAsk

final class OpInterpreterTests: XCTestCase {
  let page = Vec2(612, 792)
  let interpreter = OpInterpreter(style: InkStyle(colorHex: 0x112233, penWidth: 2))

  private func op(_ json: String) -> AskOp {
    try! JSONDecoder().decode(AskOp.self, from: Data(json.utf8))
  }

  private func result(_ json: String) -> Result<InkOutput, DrawFailure> { interpreter.interpret(op(json), pageSize: page) }

  private func points(_ n: Int, _ f: (Int) -> String) -> String { "[" + (0..<n).map(f).joined(separator: ",") + "]" }

  // MARK: What each op makes

  func testEveryOpMakesInkOnThePage() {
    let ops = [
      #"{"k":"stroke","points":[[10,10],[50,30,0.2],[90,10,1],[130,60]]}"#,
      #"{"k":"line","from":[10,10],"to":[200,90]}"#,
      #"{"k":"arrow","from":[10,10],"to":[200,90]}"#,
      #"{"k":"rect","x":20,"y":20,"w":100,"h":60}"#,
      #"{"k":"ellipse","x":20,"y":20,"w":100,"h":60,"text":"hi"}"#,
      #"{"k":"diamond","x":20,"y":20,"w":100,"h":60,"text":"ok?"}"#,
      #"{"k":"text","x":300,"y":20,"size":20,"text":"centred","align":"center"}"#,
      #"{"k":"curve","points":[[10,10],[60,90],[120,10],[200,80]]}"#,
      #"{"k":"text","x":20,"y":20,"size":20,"text":"F = ma"}"#,
      #"{"k":"graph","x":20,"y":20,"w":200,"h":120,"xRange":[-6.3,6.3],"yRange":[-2,2],"fns":["sin(x)","cos(x)"],"axes":true}"#,
      #"{"k":"highlight","x":20,"y":20,"w":200,"h":24}"#,
    ]
    for json in ops {
      guard case .success(let output) = result(json) else { XCTFail(json); continue }
      XCTAssertFalse(output.paths.isEmpty, json)
      for path in output.paths {
        XCTAssertFalse(path.points.isEmpty, json)
        for p in path.points {
          XCTAssertTrue(p.p.x >= 0 && p.p.x <= page.x && p.p.y >= 0 && p.p.y <= page.y, "\(json) leaves the page: \(p.p)")
          XCTAssertTrue(p.r > 0 && p.r.isFinite, json)
        }
        let nodes = StrokeNodeBuilder.nodes(for: path)
        XCTAssertFalse(nodes.isEmpty, json)
        XCTAssertTrue(nodes.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.r > 0 }, json)
        if nodes.count > 1 { XCTAssertEqual(nodes.count % 2, 1, "\(json): end, control, end, ...") }
      }
    }
  }

  func testTheOpsColourAndWidthWinOverTheDefaults() {
    guard case .success(let plain) = result(smallLine), case .success(let styled) = result(##"{"k":"line","from":[1,1],"to":[9,9],"color":"#FF0000","width":6}"##) else { return XCTFail() }
    XCTAssertEqual(plain.color, InkColor(hex: 0x112233))
    XCTAssertEqual(plain.paths[0].points[0].r, 1)
    XCTAssertEqual(styled.color, InkColor(hex: 0xFF0000))
    XCTAssertEqual(styled.paths[0].points[0].r, 3)
  }

  func testPressureChangesTheWidth() {
    guard case .success(let out) = result(#"{"k":"stroke","points":[[10,10,0],[20,20,0.5],[30,30,1]]}"#) else { return XCTFail() }
    let radii = out.paths[0].points.map(\.r)
    XCTAssertEqual(radii[1], 1, accuracy: 1e-9)
    XCTAssertLessThan(radii[0], radii[1])
    XCTAssertLessThan(radii[1], radii[2])
  }

  func testAHighlightIsTranslucentOneShapeInsideItsBox() {
    guard case .success(let out) = result(#"{"k":"highlight","x":100,"y":100,"w":300,"h":90}"#) else { return XCTFail() }
    XCTAssertEqual(out.color.alpha, 89, "35 %")
    XCTAssertTrue(out.unionized, "overlapping bars must not darken each other")
    XCTAssertGreaterThan(out.paths.count, 1)
    let box = out.bounds!
    XCTAssertEqual(box.minX, 100, accuracy: 1e-6)
    XCTAssertEqual(box.maxX, 400, accuracy: 1e-6)
    XCTAssertEqual(box.minY, 100, accuracy: 1e-6)
    XCTAssertEqual(box.maxY, 190, accuracy: 1e-6)
  }

  // MARK: Shapes with text, centred text

  func testTextInsideAShapeIsCentredAndShrunkOrWrappedToFit() {
    let frame = Rect(x: 100, y: 200, width: 160, height: 80)
    let cases: [(String, String, Double)] = [
      ("rect", "short", 1), ("rect", "a much longer label that has to wrap or shrink to stay in the box", 1),
      ("ellipse", "inside an ellipse with more words than fit on one line", 0.71), ("diamond", "decision?", 0.5),
      ("diamond", "a long question that cannot fit in a small diamond at all", 0.5), ("rect", "size 60 asked", 1),
    ]
    for (kind, text, inner) in cases {
      let size = text == "size 60 asked" ? #","size":60"# : ""
      guard case .success(let out) = result(#"{"k":"\#(kind)","x":100,"y":200,"w":160,"h":80,"text":"\#(text)"\#(size)}"#) else { return XCTFail(kind) }
      XCTAssertGreaterThan(out.paths.count, 1, "\(kind): the shape and its letters")
      let shape = out.paths[0]
      let label = out.paths.dropFirst().flatMap(\.points).map(\.p)
      let box = Rect(x: frame.mid.x - frame.width * inner / 2, y: frame.mid.y - frame.height * inner / 2, width: frame.width * inner, height: frame.height * inner)
      for p in label { XCTAssertTrue(box.insetBy(dx: -0.5, dy: -0.5).contains(p), "\(kind) '\(text)': \(p) is outside \(box)") }
      let lo = label.map(\.x).min()!, hi = label.map(\.x).max()!
      XCTAssertEqual((lo + hi) / 2, frame.mid.x, accuracy: 0.2 * frame.width, "\(kind) '\(text)' is centred")
      XCTAssertTrue(shape.points.count >= 5)
    }
    guard case .success(let tiny) = result(#"{"k":"rect","x":100,"y":200,"w":14,"h":10,"text":"no room"}"#) else { return XCTFail() }
    XCTAssertEqual(tiny.paths.count, 1, "a shape too small for text is drawn without it")
  }

  func testCentredTextIsCentredOnItsXAndStaysOnThePage() {
    guard case .success(let out) = result(#"{"k":"text","x":300,"y":100,"size":20,"text":"centre\nof this","align":"center"}"#) else { return XCTFail() }
    let box = out.bounds!
    XCTAssertEqual(box.mid.x, 300, accuracy: 6)
    guard case .success(let edge) = result(#"{"k":"text","x":20,"y":100,"size":20,"text":"a long centred sentence near the left edge of the page","align":"center"}"#) else { return XCTFail() }
    XCTAssertGreaterThanOrEqual(edge.bounds!.minX, -1, "wrapped within the room on the page, not cut")
  }

  // MARK: Hostile and wrong values

  func testRefusedOps() {
    let big = points(401) { "[\($0),\($0)]" }
    let huge = points(10_000) { "[\($0 % 600),\(($0 * 7) % 700)]" }
    let deep = String(repeating: "(", count: 400) + "x" + String(repeating: ")", count: 400)
    let cases: [(String, DrawFailure)] = [
      (#"{"k":"hologram","x":1}"#, .unsupported),
      (#"{"k":"stroke"}"#, .invalid),
      (#"{"k":"stroke","points":[]}"#, .invalid),
      (#"{"k":"stroke","points":[[1]]}"#, .invalid),
      (#"{"k":"stroke","points":[["a","b"]]}"#, .invalid),
      (#"{"k":"stroke","points":\#(big)}"#, .invalid),
      (#"{"k":"stroke","points":\#(huge)}"#, .invalid),
      (#"{"k":"curve","points":[[1,1]]}"#, .invalid),
      (#"{"k":"line","from":["nan",1],"to":[5,5]}"#, .invalid),
      (#"{"k":"line","from":[1,1],"to":["inf",5]}"#, .invalid),
      (#"{"k":"line","from":[1e308,1],"to":[5,5]}"#, .invalid),
      (#"{"k":"line","from":[1e300,1e300],"to":[-1e300,5]}"#, .invalid),
      (#"{"k":"arrow","from":[5,5],"to":[5,5]}"#, .invalid),
      (#"{"k":"rect","x":1,"y":1,"w":0,"h":0}"#, .invalid),
      (#"{"k":"rect","x":"nan","y":1,"w":10,"h":10}"#, .invalid),
      (#"{"k":"rect","x":1,"y":1,"w":1e308,"h":10}"#, .invalid),
      (#"{"k":"ellipse","x":1,"y":1,"w":10,"h":0}"#, .invalid),
      (#"{"k":"diamond","x":1,"y":1,"w":10,"h":0}"#, .invalid),
      (#"{"k":"rect","x":1,"y":1,"w":100,"h":50,"text":"x","size":"nan"}"#, .invalid),
      (#"{"k":"highlight","x":1,"y":1,"w":0.2,"h":30}"#, .invalid),
      (#"{"k":"text","x":1,"y":1,"size":0,"text":"hi"}"#, .invalid),
      (#"{"k":"text","x":1,"y":1,"size":-5,"text":"hi"}"#, .invalid),
      (#"{"k":"text","x":1,"y":1,"size":"nan","text":"hi"}"#, .invalid),
      (#"{"k":"text","x":1,"y":1,"size":12,"text":""}"#, .invalid),
      (#"{"k":"text","x":1,"y":1,"size":12,"text":"hi","maxWidth":"inf"}"#, .invalid),
      (#"{"k":"text","x":1,"y":1,"size":12}"#, .invalid),
      (#"{"k":"graph","x":10,"y":10,"w":200,"h":100,"xRange":[1,1],"yRange":[0,1],"fns":["x"]}"#, .invalid),
      (#"{"k":"graph","x":10,"y":10,"w":200,"h":100,"xRange":[0,1],"yRange":[0,1],"fns":[]}"#, .invalid),
      (#"{"k":"graph","x":10,"y":10,"w":200,"h":100,"xRange":[0,1],"yRange":[0,1],"fns":["x","x","x","x","x"]}"#, .invalid),
      (#"{"k":"graph","x":10,"y":10,"w":200,"h":100,"xRange":[0,1],"yRange":[0,1],"fns":["system(x)"]}"#, .invalid),
      (#"{"k":"graph","x":10,"y":10,"w":200,"h":100,"xRange":[0,1],"yRange":[0,1],"fns":["\#(deep)"]}"#, .invalid),
      (#"{"k":"graph","x":10,"y":10,"w":5,"h":100,"xRange":[0,1],"yRange":[0,1],"fns":["x"]}"#, .invalid),
      (#"{"k":"undo","ids":["d1"]}"#, .invalid),
      (#"{"k":"line","from":[-500,-500],"to":[-100,-100]}"#, .outside),
      (#"{"k":"rect","x":2000,"y":2000,"w":50,"h":50}"#, .outside),
      (#"{"k":"text","x":-900,"y":5,"size":12,"text":"gone"}"#, .outside),
    ]
    for (json, failure) in cases {
      switch result(json) {
      case .success: XCTFail("should fail \(failure): \(json.prefix(100))")
      case .failure(let f): XCTAssertEqual(f, failure, String(json.prefix(100)))
      }
    }
  }

  func testNoOpReachesAStrokeWithANonFiniteNode() {
    let weird = ["0", "-0", "1e-320", "5e-324", "1e6", "-1e6", "1e6001", "0.1", "123456.789"]
    for a in weird { for b in weird {
      for json in [
        #"{"k":"line","from":[\#(a),\#(b)],"to":[\#(b),\#(a)],"width":\#(a)}"#,
        #"{"k":"rect","x":\#(a),"y":\#(b),"w":\#(b),"h":\#(a)}"#,
        #"{"k":"ellipse","x":\#(a),"y":\#(b),"w":\#(b),"h":\#(a),"width":\#(b)}"#,
        #"{"k":"text","x":\#(a),"y":\#(b),"size":\#(a),"text":"é"}"#,
        #"{"k":"highlight","x":\#(a),"y":\#(b),"w":\#(a),"h":\#(b)}"#,
        #"{"k":"stroke","points":[[\#(a),\#(b),\#(a)],[\#(b),\#(a),\#(b)],[\#(a),\#(a)]]}"#,
      ] {
        guard case .success(let out) = result(json) else { continue }
        for path in out.paths {
          for node in StrokeNodeBuilder.nodes(for: path) {
            XCTAssertTrue(node.x.isFinite && node.y.isFinite && node.r.isFinite && node.r > 0, json)
            XCTAssertTrue(node.x >= -0.001 && node.x <= 612.001 && node.y >= -0.001 && node.y <= 792.001, "\(json) \(node)")
          }
        }
      }
    } }
  }

  func testNumbersAsStringsAreAccepted() {
    guard case .success(let a) = result(#"{"k":"rect","x":"20","y":" 30 ","w":"100","h":"50","width":"3"}"#),
          case .success(let b) = result(#"{"k":"rect","x":20,"y":30,"w":100,"h":50,"width":3}"#) else { return XCTFail() }
    XCTAssertEqual(a, b)
  }

  // MARK: Page edges

  func testAFrameOnlySlightlyOffThePageIsSlidBackTheRestIsClipped() {
    guard case .success(let nudged) = result(#"{"k":"rect","x":540,"y":700,"w":100,"h":60}"#) else { return XCTFail() }
    XCTAssertEqual(nudged.bounds!.maxX - nudged.paths[0].points[0].r, 612, accuracy: 1e-6, "slid left to end at the page's edge")
    XCTAssertEqual(nudged.paths.count, 1, "whole, not cut")
    guard case .success(let clipped) = result(#"{"k":"rect","x":500,"y":700,"w":400,"h":400}"#) else { return XCTFail() }
    XCTAssertGreaterThan(clipped.paths.count, 1, "a frame far off the page is cut at its edge")
    for p in clipped.paths.flatMap(\.points) { XCTAssertTrue(p.p.x <= 612 && p.p.y <= 792) }
    guard case .success(let line) = result(#"{"k":"line","from":[-50,400],"to":[300,400]}"#) else { return XCTFail() }
    XCTAssertEqual(line.paths[0].points.first!.p.x, 0, accuracy: 1e-9, "a line is cut, not slid")
  }

  func testTextWrapsAtTheEdgeOfThePageByDefault() {
    guard case .success(let out) = result(#"{"k":"text","x":300,"y":20,"size":20,"text":"the quick brown fox jumps over the lazy dog"}"#) else { return XCTFail() }
    XCTAssertLessThanOrEqual(out.bounds!.maxX, 612)
    XCTAssertGreaterThan(out.bounds!.height, 30, "on several lines")
  }

  // MARK: The wire

  func testOpsDecodeWithUnknownFieldsAndARenamedVocabulary() {
    let decoded = op(#"{"k":"line","from":[1,2],"to":[3,4],"flourish":{"a":[1]},"color":"f00","page":3}"#)
    XCTAssertEqual(decoded.shape, .line(from: Vec2(1, 2), to: Vec2(3, 4)))
    XCTAssertEqual(decoded.colorHex, 0xFF0000)
    XCTAssertEqual(decoded.page, 3)
    var short = OpVocabulary()
    short.line = "l"
    short.from = "a"
    short.to = "b"
    let renamed = AskOp(json: JSONValue.parse(Data(#"{"k":"l","a":[1,2],"b":[3,4]}"#.utf8))!, vocabulary: short)
    XCTAssertEqual(renamed.shape, .line(from: Vec2(1, 2), to: Vec2(3, 4)))
    XCTAssertEqual(AskOp(json: JSONValue.parse(Data(smallLine.utf8))!, vocabulary: short).shape, .unsupported(kind: "line"), "a renamed key is the only spelling")
  }

  func testRandomGarbageNeverCrashesTheDecoders() {
    var generator = SystemRandomNumberGenerator()
    let seeds = [smallLine, drawLine(3, "d1", smallLine), #"{"n":2,"t":"need","id":"a","kind":"page","pages":[1,2],"width":900}"#,
                 #"{"k":"graph","x":1,"y":1,"w":50,"h":50,"xRange":[0,1],"yRange":[0,1],"fns":["x"]}"#]
    for _ in 0..<3000 {
      var bytes = Array(seeds.randomElement(using: &generator)!.utf8)
      for _ in 0..<Int.random(in: 1...6, using: &generator) {
        switch Int.random(in: 0..<3, using: &generator) {
        case 0 where !bytes.isEmpty: bytes[Int.random(in: 0..<bytes.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
        case 1 where !bytes.isEmpty: bytes.remove(at: Int.random(in: 0..<bytes.count, using: &generator))
        default: bytes.insert(UInt8.random(in: 0...255, using: &generator), at: Int.random(in: 0...bytes.count, using: &generator))
        }
      }
      let data = Data(bytes)
      if let line = AskLine.parse(data), case .draw(_, let op) = line.payload { _ = interpreter.interpret(op, pageSize: page) }
      _ = try? JSONDecoder().decode(AskOp.self, from: data)
    }
  }
}
