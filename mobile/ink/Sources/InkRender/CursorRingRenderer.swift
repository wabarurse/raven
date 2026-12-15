import Foundation
import Metal
import InkCore

/// Mirrors `RingUniforms` in the cursor shader: 32 bytes, explicit padding.
struct RingUniforms {
  var centre = SIMD2<Float>(0, 0)
  var viewport = SIMD2<Float>(0, 0)
  var radius: Float = 0
  var pixelsPerPoint: Float = 1
  var pad0: Float = 0
  var pad1: Float = 0
}

/// Draws a tool's ring (the eraser's area) over the pages, in the same pass, through the same camera: the centre is a point
/// of the notebook (page units) and the radius is page units, so the ring on the glass is `radius x zoom` points across,
/// exact at every zoom, and it moves with the page. It writes no union state and needs no page.
public final class CursorRingRenderer {
  private let pipeline: MTLRenderPipelineState

  public init(context: MetalContext) throws {
    pipeline = try context.pipeline(vertex: "cursorRingVertex", fragment: "cursorRingFragment")
  }

  public func encode(_ ring: ToolCursor.Ring, camera: Camera, pixelsPerPoint: Float, into encoder: MTLRenderCommandEncoder) {
    var u = RingUniforms()
    let centre = camera.viewPoint(fromNotebook: ring.centre)
    u.centre = SIMD2<Float>(Float(centre.x), Float(centre.y))
    u.viewport = SIMD2<Float>(Float(camera.viewport.x), Float(camera.viewport.y))
    u.radius = Float(ring.radius * camera.zoom)
    u.pixelsPerPoint = pixelsPerPoint
    encoder.setRenderPipelineState(pipeline)
    encoder.setVertexBytes(&u, length: MemoryLayout<RingUniforms>.stride, index: 0)
    encoder.setFragmentBytes(&u, length: MemoryLayout<RingUniforms>.stride, index: 0)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
  }
}
