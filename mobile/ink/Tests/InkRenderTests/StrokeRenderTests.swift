import XCTest
import Metal
import simd
import InkCore
@testable import InkRender

final class StrokeRenderTests: XCTestCase {
  func node(_ x: Double, _ y: Double, _ r: Double) -> StrokeNode { StrokeNode(Vec2(x, y), radius: r) }

  func makeContext() throws -> MetalContext {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    return try MetalContext()
  }

  // MARK: Instances

  func testSegmentInstanceIs44BytesLikeTheShaderStruct() {
    XCTAssertEqual(MemoryLayout<SegmentInstance>.size, 44)
    XCTAssertEqual(MemoryLayout<SegmentInstance>.stride, 44)
  }

  func testInstancesFollowTheStrokesInOrderWithFlags() {
    let store = StrokeStore()
    let page = PageID()
    let a = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFF0000), nodes: StrokeChain.smooth((0..<5).map { node(Double($0) * 4, 0, 1) }))
    let dot = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0x00FF00), nodes: [node(3, 3, 2)])
    store.append(contentsOf: [a, dot], to: page)
    let p = store.strokes(on: page)!
    var out = [SegmentInstance](repeating: SegmentInstance(ax: 0, ay: 0, ar: 0, bx: 0, by: 0, br: 0, cx: 0, cy: 0, cr: 0, color: 0, flags: 0), count: p.segmentCount)
    var written = 0
    for stroke in p.strokes {
      written += out.withUnsafeMutableBufferPointer { StrokeInstances.write(stroke, to: $0.baseAddress! + written) }
    }
    XCTAssertEqual(written, 4)
    let flagBits: UInt32 = SegmentInstance.isLast | SegmentInstance.isDot
    XCTAssertEqual(out.map { $0.flags & flagBits }, [0, 0, SegmentInstance.isLast, SegmentInstance.isLast | SegmentInstance.isDot])
    // Every instance of a stroke carries the stroke's token (from its id, not its place: a piece put back by an undo keeps it);
    // the next stroke has another.
    let tokens = out.map { $0.flags >> SegmentInstance.tokenShift }
    XCTAssertEqual(tokens, [SegmentInstance.token(for: a.id), SegmentInstance.token(for: a.id), SegmentInstance.token(for: a.id), SegmentInstance.token(for: dot.id)])
    XCTAssertNotEqual(SegmentInstance.token(for: a.id), SegmentInstance.token(for: dot.id))
    XCTAssertNotEqual(SegmentInstance.token(for: StrokeID(UInt64(SegmentInstance.liveToken) - 1)), SegmentInstance.liveToken, "no committed stroke has the live token")
    XCTAssertEqual(out[0].color, a.color.packed)
    XCTAssertEqual(out[3].color, dot.color.packed)
    XCTAssertEqual(out[1].ax, out[0].cx, "neighbours share their node")
    XCTAssertEqual(out[3].ar, 2)
  }

  // MARK: Metal

  func testShadersCompileAndEveryPipelineBuilds() throws {
    let context = try makeContext()
    for fragment in ["paperFillFragment", "gridRulingFragment", "pageShadowFragment"] { _ = try context.pipeline(fragment: fragment) }
    _ = try context.pipeline(vertex: "strokeSegmentVertex", fragment: "strokeSegmentFragment", writesUnion: true)
    _ = try context.pipeline(vertex: "strokeSegmentIndexedVertex", fragment: "strokeSegmentFragment", writesUnion: true)
    XCTAssertThrowsError(try context.pipeline(fragment: "noSuchFragment"))
  }

  /// Renders strokes with the real pipeline into a texture and compares the pixels with the CPU
  /// reference: the coverage of the stroke at the pixel centre, 4 device pixels per page unit.
  /// The thinnest pen (thickness 0.1: radius 0.05, down to 0.026 at the lightest force) shown at 1 and 4
  /// device pixels per unit is a faint, continuous line, never a gap: the shader's one-pixel ramp gives the
  /// centre line at least half coverage whatever the radius.
  func testAHairlineNeverVanishes() throws {
    let context = try makeContext()
    guard context.device.hasUnifiedMemory else { throw XCTSkip("readback below assumes unified memory") }
    for ppu in [1, 4] {
      let px = Double(ppu)
      let y = 50 + 0.5 / px  // the line runs through the pixel centres of row 50 * px
      let store = StrokeStore()
      let page = Page(size: Vec2(100, 100), paper: PaperTemplate.blank.makePaper())
      let line = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(10, y, 0.026), to: node(90, y, 0.026)))
      store.append(contentsOf: [line], to: page.id)
      let image = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: ppu)
      let row = Int(50 * px)
      for x in Int(12 * px)..<Int(88 * px) {
        let got = image.value(x, row)
        XCTAssertGreaterThanOrEqual(got, 0.45, "pixel \(x) at \(px) px/unit: a hairline keeps its coverage (0.5 + radius x pixels per unit at the centre line)")
        XCTAssertEqual(got, StrokeGeometry.coverage(of: line, at: Vec2((Double(x) + 0.5) / px, (Double(row) + 0.5) / px), pixelsPerUnit: px), accuracy: 0.06)
      }
    }
  }

  /// The widest line the pen can make: thickness 5 at firm force (3.4x, radius 8.5), ramping up from the
  /// lightest (0.51x) and turning back on itself, so its own segments overlap heavily. The GPU's union equals
  /// the CPU reference: no seams, double-blended overlaps or clipped quads at the new maximum.
  func testTheWidestPenLineMatchesTheCPUReference() throws {
    let context = try makeContext()
    guard context.device.hasUnifiedMemory else { throw XCTSkip("readback below assumes unified memory") }
    let store = StrokeStore()
    let page = Page(size: Vec2(100, 100), paper: PaperTemplate.blank.makePaper())
    let rMin = 2.5 * ForceResponseCurve.lightFactor, rMax = 2.5 * ForceResponseCurve.firmFactor
    var points: [StrokeNode] = []
    for k in 0..<14 {
      let t = Double(k) / 13
      points.append(node(50 + 30 * cos(t * 1.6 * .pi), 50 + 22 * sin(t * 2.4 * .pi), rMin + (rMax - rMin) * min(1, t * 1.5)))
    }
    let stroke = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.smooth(points))
    store.append(contentsOf: [stroke], to: page.id)
    let image = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4)
    var worst = 0.0, total = 0.0, samples = 0.0, inked = 0.0
    for py in stride(from: 0, to: image.size, by: 2) {
      for px in stride(from: 0, to: image.size, by: 2) {
        let expected = StrokeGeometry.coverage(of: stroke, at: Vec2((Double(px) + 0.5) / 4, (Double(py) + 0.5) / 4), pixelsPerUnit: 4)
        let got = image.value(px, py)
        worst = max(worst, abs(got - expected))
        total += abs(got - expected)
        samples += 1
        inked += got
      }
    }
    XCTAssertGreaterThan(inked / samples, 0.1, "the stroke covers a good part of the page (it is that wide)")
    XCTAssertLessThan(worst, 0.06, "no pixel is far from the reference")
    XCTAssertLessThan(total / samples, 0.004, "and on average they agree closely")
  }

  func testGPUCoverageMatchesTheCPUReference() throws {
    let context = try makeContext()
    guard context.device.hasUnifiedMemory else { throw XCTSkip("readback below assumes unified memory") }
    let store = StrokeStore()
    let page = Page(size: Vec2(100, 100), paper: PaperTemplate.blank.makePaper())
    var curve: [StrokeNode] = []
    for k in 0..<9 { curve.append(node(12 + Double(k) * 9, 50 + 22 * sin(Double(k) * 0.8), 1.5 + 0.8 * sin(Double(k) * 0.5))) }
    let chain = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.smooth(curve))
    let line = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(10, 15, 0.5), to: node(90, 15, 0.5)))
    let dot = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: [node(50, 90, 3)])
    store.append(contentsOf: [chain, line, dot], to: page.id)

    let image = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4)
    let pixels = image.size

    let strokes = store.strokes(on: page.id)!.strokes
    var worst = 0.0, total = 0.0, samples = 0.0
    for py in stride(from: 0, to: pixels, by: 3) {
      for px in stride(from: 0, to: pixels, by: 3) {
        let p = Vec2((Double(px) + 0.5) / 4, (Double(py) + 0.5) / 4)
        // Three strokes that do not overlap: their exact union is the larger of their coverages.
        let expected = strokes.map { StrokeGeometry.coverage(of: $0, at: p, pixelsPerUnit: 4) }.max() ?? 0
        let got = image.value(px, py)
        worst = max(worst, abs(got - expected))
        total += abs(got - expected)
        samples += 1
      }
    }
    XCTAssertLessThan(worst, 0.06, "no pixel is far from the reference")
    XCTAssertLessThan(total / samples, 0.004, "and on average they agree closely")
  }
}

/// The live stroke (F2): drawn from its own buffer, then folded into the page.
final class LiveStrokeRenderTests: XCTestCase {
  func node(_ x: Double, _ y: Double, _ r: Double) -> StrokeNode { StrokeNode(Vec2(x, y), radius: r) }

  func makeContext() throws -> MetalContext {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    return try MetalContext()
  }

  func curve() -> [StrokeNode] {
    var points: [StrokeNode] = []
    for k in 0..<10 { points.append(node(10 + Double(k) * 8, 40 + 18 * sin(Double(k) * 0.9), 1.2 + 0.6 * sin(Double(k) * 0.6))) }
    return StrokeChain.smooth(points)
  }

  /// Drawing a stroke live and drawing it committed give the same pixels: this is what makes pen-up
  /// invisible.
  func testLiveStrokeEqualsTheCommittedOnePixelForPixel() throws {
    let context = try makeContext()
    let page = Page(size: Vec2(100, 100), paper: PaperTemplate.blank.makePaper())
    let nodes = curve()

    let committed = StrokeStore()
    committed.append(Stroke(id: committed.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: nodes), to: page.id)
    let a = try RenderHarness.render(context: context, store: committed, page: page, pixelsPerUnit: 4)

    let live = StrokeStore()
    live.setLive(page: page.id, id: live.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: nodes)
    let b = try RenderHarness.render(context: context, store: live, page: page, pixelsPerUnit: 4)
    XCTAssertEqual(a.bytes, b.bytes)
    XCTAssertGreaterThan(a.bytes.filter { $0 > 200 }.count, 100, "the stroke drew something")
  }

  /// Growing the live stroke one segment at a time never leaves a trace of an earlier end: the frame
  /// after each extension equals the committed stroke of that length (the page's tail append would
  /// draw each old end circle again).
  func testEveryExtensionOfTheLiveStrokeEqualsTheCommittedStrokeOfThatLength() throws {
    let context = try makeContext()
    let page = Page(size: Vec2(100, 100), paper: PaperTemplate.blank.makePaper())
    let nodes = curve()
    let live = StrokeStore()
    let id = live.makeStrokeID()
    var n = 3
    while n <= nodes.count {
      live.setLive(page: page.id, id: id, color: InkColor(hex: 0xFFFFFF), nodes: Array(nodes[0..<n]))
      let a = try RenderHarness.render(context: context, store: live, page: page, pixelsPerUnit: 4)
      let reference = StrokeStore()
      reference.append(Stroke(id: id, color: InkColor(hex: 0xFFFFFF), nodes: Array(nodes[0..<n])), to: page.id)
      let b = try RenderHarness.render(context: context, store: reference, page: page, pixelsPerUnit: 4)
      XCTAssertEqual(a.bytes, b.bytes, "\(n) nodes")
      n += 2
    }
  }

  /// Pen-up: the frame after the fold is the frame before it.
  func testFoldingTheLiveStrokeIntoThePageChangesNoPixel() throws {
    let context = try makeContext()
    let page = Page(size: Vec2(100, 100), paper: PaperTemplate.blank.makePaper())
    let store = StrokeStore()
    let old = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0x8080FF), nodes: StrokeChain.line(from: node(10, 10, 1), to: node(90, 70, 2)))
    store.append(old, to: page.id)
    let id = store.makeStrokeID()
    let stroke = Stroke(id: id, color: InkColor(hex: 0xFFFFFF), nodes: curve())
    store.setLive(page: page.id, id: id, color: stroke.color, nodes: stroke.nodes)
    let before = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4)
    store.commitLive(stroke, to: page.id)
    XCTAssertNil(store.live)
    XCTAssertEqual(store.strokes(on: page.id)?.count, 2)
    let after = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4)
    XCTAssertEqual(before.bytes, after.bytes)
  }
}
