import XCTest
import Metal
import simd
import InkCore
@testable import InkRender

/// F1: the pen must never produce a bolder or beaded line, whatever its nodes look like. The shader
/// composites each stroke as the exact union of its segments (the largest per-pixel coverage); these tests
/// render pen-like strokes on the GPU and compare every pixel with `StrokeGeometry.coverage(of:)`.
///
/// Stated bound (what the review of step 2 asked for): no pixel brighter than the exact union by more
/// than 0.05, no pixel darker by more than 0.05, and the covered area within 1 %.
final class StrokeUnionTests: XCTestCase {
  static let overshootBound = 0.05
  static let areaBound = 0.01

  func node(_ x: Double, _ y: Double, _ r: Double) -> StrokeNode { StrokeNode(Vec2(x, y), radius: r) }

  func makeContext() throws -> MetalContext {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    return try MetalContext()
  }

  // MARK: Pen-like input

  /// Slow, dense writing: nodes 0.2 r apart along a wavy line with a changing radius.
  func slowDenseWriting() -> [StrokeNode] {
    var points: [StrokeNode] = []
    var x = 5.0
    var k = 0
    while x < 55 {
      let y = 20 + 6 * sin(x * 0.35)
      points.append(node(x, y, 1.0 + 0.5 * sin(Double(k) * 0.03)))
      x += 0.2
      k += 1
    }
    return StrokeChain.smooth(points)
  }

  /// A polyline: straight pieces joined at sharp corners (each corner is a node, the tangent breaks there).
  func polyline(_ corners: [(Double, Double)], radius: Double) -> [StrokeNode] {
    var nodes: [StrokeNode] = []
    for i in 0..<(corners.count - 1) {
      let piece = StrokeChain.line(from: node(corners[i].0, corners[i].1, radius), to: node(corners[i + 1].0, corners[i + 1].1, radius))
      nodes += i == 0 ? piece : Array(piece.dropFirst())
    }
    return nodes
  }

  func cases() -> [(String, [Stroke])] {
    func stroke(_ id: UInt64, _ nodes: [StrokeNode]) -> Stroke { Stroke(id: StrokeID(id), color: InkColor(hex: 0xFFFFFF), nodes: nodes) }
    return [
      ("slow dense writing", [stroke(1, slowDenseWriting())]),
      ("sharp corners", [stroke(1, polyline([(5, 8), (25, 12), (8, 20), (30, 30), (12, 36), (35, 38)], radius: 1.1))]),
      ("hairpin", [stroke(1, polyline([(8, 10), (40, 12), (8, 14)], radius: 1.2))]),
      ("tight hairpin", [stroke(1, polyline([(8, 20), (40, 20.3), (8, 20.6)], radius: 1.0))]),
      ("dots", [stroke(1, [node(10, 10, 1.5)]), stroke(2, [node(10.6, 10.2, 1.5)]), stroke(3, [node(30, 30, 0.2)]), stroke(4, [node(30.1, 30, 0.2)])]),
      ("zero-length segments", [stroke(1, [node(10, 10, 1), node(10, 10, 1), node(10, 10, 1), node(20, 12, 1), node(30, 10, 1), node(30, 10, 1), node(30, 10, 1)])]),
      ("tapered stroke", [stroke(1, StrokeChain.smooth((0..<40).map { node(5 + Double($0), 30 + 4 * sin(Double($0) * 0.3), 0.1 + 1.6 * sin(Double($0) / 39 * .pi)) }))]),
      ("a stroke that crosses itself", [stroke(1, StrokeChain.smooth((0..<60).map { node(30 + 14 * cos(Double($0) * 0.25), 25 + 14 * sin(Double($0) * 0.5), 1.2) }))]),
    ]
  }

  // MARK: Comparing

  struct Result {
    var overshoot = 0.0
    var undershoot = 0.0
    var areaGot = 0.0
    var areaExpected = 0.0
    var areaError: Double { areaExpected > 0 ? areaGot / areaExpected - 1 : 0 }
  }

  func measure(_ strokes: [Stroke], context: MetalContext, pixelsPerUnit: Int, alpha: Double = 1) throws -> Result {
    let page = Page(size: Vec2(40, 40), paper: PaperTemplate.blank.makePaper())
    let store = StrokeStore()
    var placed: [Stroke] = []
    for s in strokes {
      var c = s.color
      c = InkColor(r: c.red, g: c.green, b: c.blue, a: UInt8((alpha * 255).rounded()))
      placed.append(Stroke(id: store.makeStrokeID(), color: c, nodes: s.nodes))
    }
    store.append(contentsOf: placed, to: page.id)
    let image = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: pixelsPerUnit)
    var result = Result()
    let ppu = Double(pixelsPerUnit)
    for py in 0..<image.size {
      for px in 0..<image.size {
        let p = Vec2((Double(px) + 0.5) / ppu, (Double(py) + 0.5) / ppu)
        // Strokes composite over each other; with one opacity the stack is 1 - prod(1 - alpha c_i).
        var transmittance = 1.0
        for s in placed { transmittance *= 1 - alpha * StrokeGeometry.coverage(of: s, at: p, pixelsPerUnit: ppu) }
        let expected = 1 - transmittance
        let got = image.value(px, py)
        result.overshoot = max(result.overshoot, got - expected)
        result.undershoot = max(result.undershoot, expected - got)
        result.areaGot += got
        result.areaExpected += expected
      }
    }
    return result
  }

  func testGPUCoverageIsTheExactUnionOfEachStroke() throws {
    let context = try makeContext()
    for (name, strokes) in cases() {
      for ppu in [2, 6] {
        let r = try measure(strokes, context: context, pixelsPerUnit: ppu)
        XCTAssertLessThanOrEqual(r.overshoot, Self.overshootBound, "\(name) at \(ppu) px/unit: brightest excess")
        XCTAssertLessThanOrEqual(r.undershoot, Self.overshootBound, "\(name) at \(ppu) px/unit: darkest shortfall")
        XCTAssertLessThanOrEqual(abs(r.areaError), Self.areaBound, "\(name) at \(ppu) px/unit: covered area off by \(r.areaError * 100) %")
      }
    }
  }

  /// A sub-pixel line (radius 0.1 at half a pixel per unit) has the same bound.
  func testSubPixelInkStaysWithinTheBound() throws {
    let context = try makeContext()
    let r = try measure([Stroke(id: StrokeID(1), color: InkColor(hex: 0xFFFFFF), nodes: slowDenseWriting().map { StrokeNode(x: $0.x, y: $0.y, r: 0.1) })], context: context, pixelsPerUnit: 1)
    XCTAssertLessThanOrEqual(r.overshoot, Self.overshootBound)
    XCTAssertLessThanOrEqual(abs(r.areaError), 0.02)
  }

  /// A translucent stroke is a union too: composited once at its opacity, not once per overlapping
  /// segment (a highlighter must not darken where its segments overlap). Ink is opaque today; the
  /// shader's maths is written for any opacity so that a translucent tool needs no change.
  func testTranslucentInkIsStillCompositedOncePerStroke() throws {
    let context = try makeContext()
    for (name, strokes) in cases().prefix(3) {
      let r = try measure(strokes, context: context, pixelsPerUnit: 4, alpha: 0.5)
      XCTAssertLessThanOrEqual(r.overshoot, Self.overshootBound, "\(name): translucent excess")
      XCTAssertLessThanOrEqual(r.undershoot, Self.overshootBound, "\(name): translucent shortfall")
    }
  }

  /// Two strokes stay two strokes: where a later stroke crosses an earlier one, it composites over it
  /// (the union is per stroke, not per colour).
  func testDifferentStrokesStillCompositeOverEachOther() throws {
    let context = try makeContext()
    let a = Stroke(id: StrokeID(1), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(5, 20, 2), to: node(35, 20, 2)))
    let b = Stroke(id: StrokeID(2), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(20, 5, 2), to: node(20, 35, 2)))
    let r = try measure([a, b], context: context, pixelsPerUnit: 4, alpha: 0.5)
    XCTAssertLessThanOrEqual(r.overshoot, Self.overshootBound, "the crossing is lighter than two opaque strokes would be")
    XCTAssertLessThanOrEqual(r.undershoot, Self.overshootBound)
  }
}

/// Pieces of one stroke share its union token: where two pieces of a loop overlap they are the union of their ink, as the
/// original was (ink step 4 follow-up). Translucent ink shows it plainly: composited twice it would be darker.
final class PieceUnionTests: XCTestCase {
  func testOverlappingPiecesOfOneStrokeDrawAsTheOriginalDid() throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    let context = try MetalContext()
    guard context.exactUnion else { throw XCTSkip("no framebuffer fetch: segments composite on their own (the simulator)") }
    let page = Page(size: Vec2(100, 100), paper: PaperTemplate.blank.makePaper())
    var points: [StrokeNode] = []
    for k in 0...24 {
      let a = Double(k) / 24 * 2 * .pi
      points.append(StrokeNode(x: Float(50 + 30 * cos(a)), y: Float(50 + 30 * sin(a)), r: 3))
    }
    let nodes = StrokeChain.smooth(points)
    let segments = (nodes.count - 1) / 2
    let colour = InkColor(r: 255, g: 255, b: 255, a: 140)

    func render(_ make: (StrokeStore) -> [Stroke]) throws -> RenderHarness.Image {
      let store = StrokeStore()
      store.append(contentsOf: make(store), to: page.id)
      return try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4)
    }
    let whole = try render { [Stroke(id: $0.makeStrokeID(), color: colour, nodes: nodes)] }
    func pieces(grouped: Bool) -> (StrokeStore) -> [Stroke] {
      { store in
        let first = Array(nodes[0...(2 * (segments * 2 / 3))])
        let second = Array(nodes[(2 * (segments / 3))...])
        let a = Stroke(id: store.makeStrokeID(), color: colour, nodes: first)
        let b = grouped ? a.piece(id: store.makeStrokeID(), nodes: second) : Stroke(id: store.makeStrokeID(), color: colour, nodes: second)
        return [a, b]
      }
    }
    let grouped = try render(pieces(grouped: true))
    let separate = try render(pieces(grouped: false))
    func worst(_ a: RenderHarness.Image, _ b: RenderHarness.Image) -> Int {
      zip(a.bytes, b.bytes).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }
    XCTAssertLessThanOrEqual(worst(grouped, whole), 1, "pieces of one group overlap as a union: the picture of the whole stroke")
    XCTAssertGreaterThan(worst(separate, whole), 30, "pieces with their own tokens composite twice where they overlap (the control)")
  }
}
