import Foundation
import Metal
import InkCore

/// The data both Swift and the shaders read for one page quad. Field order and sizes mirror
/// `PageUniforms` in ShaderSource.swift: 112 bytes, with explicit padding so no side guesses.
public struct PageUniforms {
  public var originInView = SIMD2<Float>(0, 0)
  public var size = SIMD2<Float>(0, 0)
  public var viewport = SIMD2<Float>(0, 0)
  public var scale: Float = 1
  public var pixelsPerPoint: Float = 1
  public var fill = SIMD4<Float>(0, 0, 0, 1)
  public var ink = SIMD4<Float>(0, 0, 0, 1)
  public var spacing: Float = 1
  public var lineWidth: Float = 1
  public var expand: Float = 0
  public var shadowAlpha: Float = 0
  public var shadowBlur: Float = 1
  var pad0: Float = 0
  var pad1: Float = 0
  var pad2: Float = 0
  /// A similarity applied to every stroke instance drawn with these uniforms (page units to page units): (a, b, tx, ty) with
  /// x' = a x - b y + tx, y' = b x + a y + ty, and every radius times hypot(a, b). The identity for every page; the selection layer
  /// draws the lifted selection with the transform being dragged, which is how moving thousands of strokes costs one uniform.
  public var transform = SIMD4<Float>(1, 0, 0, 0)

  public init() {}
}

/// One page, as the layers see it: the page model and where it lands on screen this frame.
public struct PageRenderFrame {
  public let page: Page
  /// Geometry (origin, size, viewport, scale) filled in by the notebook renderer; a layer copies
  /// it and sets its own colours.
  public let geometry: PageUniforms
  /// The part of the page that can be seen (plus a margin), in page units: what a layer may cull to.
  public let visibleRect: Rect

  public init(page: Page, geometry: PageUniforms, visibleRect: Rect? = nil) {
    self.page = page
    self.geometry = geometry
    self.visibleRect = visibleRect ?? Rect(origin: .zero, size: page.size)
  }
}

/// One drawable aspect of a page: its paper, its ruling, later its strokes and images. The
/// notebook renderer knows only this protocol, so a new layer is a new conformer (or a decorator
/// around one), never a change to the renderer.
public protocol PageLayerRenderer: AnyObject {
  func encode(_ frame: PageRenderFrame, into encoder: MTLRenderCommandEncoder)
}

/// Draws one page-sized quad with a fragment function; the shared part of every layer.
func drawQuad(_ uniforms: PageUniforms, pipeline: MTLRenderPipelineState, into encoder: MTLRenderCommandEncoder) {
  var u = uniforms
  encoder.setRenderPipelineState(pipeline)
  encoder.setVertexBytes(&u, length: MemoryLayout<PageUniforms>.stride, index: 0)
  encoder.setFragmentBytes(&u, length: MemoryLayout<PageUniforms>.stride, index: 0)
  encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
}
