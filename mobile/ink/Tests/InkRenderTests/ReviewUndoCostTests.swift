import XCTest
import Metal
import simd
import InkCore
@testable import InkRender

/// Review measurement: the cost of an undo on a 3 000-stroke page, the command and the next frame (the GPU buffers take the edit).
final class ReviewUndoCostTests: XCTestCase {
  func testUndoOnAThreeThousandStrokePage() throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    let context = try MetalContext()
    let store = StrokeStore()
    let page = Page(size: Vec2(612, 792), paper: PaperTemplate.blank.makePaper())
    var rng = SplitMix64(seed: 7)
    var strokes: [Stroke] = []
    for _ in 0..<3000 {
      let a = Vec2(rng.uniform(10, 600), rng.uniform(10, 780))
      var nodes: [StrokeNode] = []
      for k in 0...8 { nodes.append(StrokeNode(a + Vec2(Double(k) * 3, sin(Double(k)) * 4), radius: 1.2)) }
      strokes.append(Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.smooth(nodes)))
    }
    store.append(contentsOf: strokes, to: page.id)
    let commands = CommandStack(store: store)
    let resources = try StrokeRenderResources(context: context, store: store)
    _ = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 2, resources: resources)
    var undoMs: [Double] = [], frameMs: [Double] = [], steadyMs: [Double] = []
    for i in 0..<20 {
      var nodes: [StrokeNode] = []
      for k in 0...30 { nodes.append(StrokeNode(Vec2(100 + Double(k) * 5, 300 + Double(i)), radius: 1.5)) }
      commands.perform(AddStrokeCommand(stroke: Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFF0000), nodes: StrokeChain.smooth(nodes)), page: page.id))
      _ = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 2, resources: resources)
      var t = CACurrentMediaTime()
      _ = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 2, resources: resources)
      steadyMs.append((CACurrentMediaTime() - t) * 1000)
      t = CACurrentMediaTime()
      XCTAssertTrue(commands.undo())
      undoMs.append((CACurrentMediaTime() - t) * 1000)
      t = CACurrentMediaTime()
      _ = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 2, resources: resources)
      frameMs.append((CACurrentMediaTime() - t) * 1000)
    }
    func s(_ v: [Double]) -> String { let x = v.sorted(); return String(format: "median %.2f, worst %.2f", x[x.count / 2], x.last!) }
    print("[review undo] 3000 strokes: undo command \(s(undoMs)) ms; frame after undo \(s(frameMs)) ms; steady frame \(s(steadyMs)) ms (render + readback, Mac GPU); rebuilds \(resources.rebuildCount)")
  }
}
