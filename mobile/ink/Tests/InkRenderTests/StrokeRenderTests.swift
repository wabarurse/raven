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
    let written = out.withUnsafeMutableBufferPointer { StrokeInstances.write(p, from: 0, to: $0.baseAddress!) }
    XCTAssertEqual(written, 4)
    XCTAssertEqual(out.map { $0.flags }, [0, 0, SegmentInstance.isLast, SegmentInstance.isLast | SegmentInstance.isDot])
    XCTAssertEqual(out[0].color, a.color.packed)
    XCTAssertEqual(out[3].color, dot.color.packed)
    XCTAssertEqual(out[1].ax, out[0].cx, "neighbours share their node")
    XCTAssertEqual(out[3].ar, 2)

    // Writing from the middle gives the same instances as the tail of a full write.
    var tail = [SegmentInstance](repeating: out[0], count: 2)
    let n = tail.withUnsafeMutableBufferPointer { StrokeInstances.write(p, from: 2, to: $0.baseAddress!) }
    XCTAssertEqual(n, 2)
    XCTAssertEqual(tail, Array(out[2...]))
  }

  // MARK: Metal

  func testShadersCompileAndEveryPipelineBuilds() throws {
    let context = try makeContext()
    for fragment in ["paperFillFragment", "gridRulingFragment", "pageShadowFragment"] { _ = try context.pipeline(fragment: fragment) }
    _ = try context.pipeline(vertex: "strokeSegmentVertex", fragment: "strokeSegmentFragment")
    _ = try context.pipeline(vertex: "strokeSegmentIndexedVertex", fragment: "strokeSegmentFragment")
    XCTAssertThrowsError(try context.pipeline(fragment: "noSuchFragment"))
  }

  /// Renders strokes with the real pipeline into a texture and compares the pixels with the CPU
  /// reference: the coverage of the stroke at the pixel centre, 4 device pixels per page unit.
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

    let resources = try StrokeRenderResources(context: context, store: store)
    let pixels = 400
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pixels, height: pixels, mipmapped: false)
    descriptor.usage = .renderTarget
    descriptor.storageMode = .shared
    let texture = try XCTUnwrap(context.device.makeTexture(descriptor: descriptor))
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    let commands = try XCTUnwrap(context.queue.makeCommandBuffer())
    let encoder = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: pass))
    var uniforms = PageUniforms()
    uniforms.originInView = SIMD2<Float>(0, 0)
    uniforms.size = SIMD2<Float>(100, 100)
    uniforms.viewport = SIMD2<Float>(100, 100)
    uniforms.scale = 1
    uniforms.pixelsPerPoint = 4
    resources.beginFrame()
    resources.encode(page: page, geometry: uniforms, visible: Rect(x: 0, y: 0, width: 100, height: 100), into: encoder)
    resources.endFrame()
    encoder.endEncoding()
    commands.commit()
    commands.waitUntilCompleted()
    XCTAssertEqual(resources.statistics.strokes, 3)
    XCTAssertEqual(resources.statistics.instancesDrawn, resources.statistics.segments)

    var bytes = [UInt8](repeating: 0, count: pixels * pixels * 4)
    texture.getBytes(&bytes, bytesPerRow: pixels * 4, from: MTLRegionMake2D(0, 0, pixels, pixels), mipmapLevel: 0)

    let strokes = store.strokes(on: page.id)!.strokes
    var worst = 0.0, total = 0.0, samples = 0.0
    for py in stride(from: 0, to: pixels, by: 3) {
      for px in stride(from: 0, to: pixels, by: 3) {
        let p = Vec2((Double(px) + 0.5) / 4, (Double(py) + 0.5) / 4)
        var transmittance = 1.0
        for s in strokes {
          for i in 0..<s.segmentCount {
            transmittance *= 1 - StrokeGeometry.segmentAlpha(s.segment(i), isLast: i == s.segmentCount - 1, isDot: s.isDot, at: p, pixelsPerUnit: 4)
          }
        }
        let expected = 1 - transmittance
        let got = Double(bytes[(py * pixels + px) * 4]) / 255
        worst = max(worst, abs(got - expected))
        total += abs(got - expected)
        samples += 1
      }
    }
    XCTAssertLessThan(worst, 0.1, "no pixel is far from the reference")
    XCTAssertLessThan(total / samples, 0.01, "and on average they agree closely")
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
