import Foundation
import Metal
import InkCore

/// The paper itself: a filled page rectangle with an analytically antialiased edge.
public final class PaperFillLayer: PageLayerRenderer {
  private let pipeline: MTLRenderPipelineState

  public init(context: MetalContext) throws {
    pipeline = try context.pipeline(fragment: "paperFillFragment")
  }

  public func encode(_ frame: PageRenderFrame, into encoder: MTLRenderCommandEncoder) {
    var u = frame.geometry
    u.fill = SIMD4<Float>(frame.page.paper.fill)
    u.expand = 1
    drawQuad(u, pipeline: pipeline, into: encoder)
  }
}

/// Decorator: draws the wrapped layer, then the page's grid ruling over it. A page whose paper
/// has no grid is drawn by the wrapped layer alone.
public final class GridRulingDecorator: PageLayerRenderer {
  private let wrapped: PageLayerRenderer
  private let pipeline: MTLRenderPipelineState

  public init(wrapping wrapped: PageLayerRenderer, context: MetalContext) throws {
    self.wrapped = wrapped
    pipeline = try context.pipeline(fragment: "gridRulingFragment")
  }

  public func encode(_ frame: PageRenderFrame, into encoder: MTLRenderCommandEncoder) {
    wrapped.encode(frame, into: encoder)
    guard case .grid(let spacing, let lineWidth, let color) = frame.page.paper.ruling else { return }
    var u = frame.geometry
    u.ink = SIMD4<Float>(color)
    u.spacing = Float(spacing)
    u.lineWidth = Float(lineWidth)
    u.expand = 1
    drawQuad(u, pipeline: pipeline, into: encoder)
  }
}

/// Decorator: a soft shadow under whatever the wrapped layer draws (so it composes with any
/// paper). Drawn first, so the wrapped layer covers it.
public final class PageShadowDecorator: PageLayerRenderer {
  private let wrapped: PageLayerRenderer
  private let pipeline: MTLRenderPipelineState
  private let blur: Float
  private let alpha: Float

  public init(wrapping wrapped: PageLayerRenderer, context: MetalContext, blur: Float = 14, alpha: Float = 0.6) throws {
    self.wrapped = wrapped
    self.blur = blur
    self.alpha = alpha
    pipeline = try context.pipeline(fragment: "pageShadowFragment")
  }

  public func encode(_ frame: PageRenderFrame, into encoder: MTLRenderCommandEncoder) {
    var u = frame.geometry
    u.shadowBlur = blur
    u.shadowAlpha = alpha
    u.expand = blur + 4
    drawQuad(u, pipeline: pipeline, into: encoder)
    wrapped.encode(frame, into: encoder)
  }
}
