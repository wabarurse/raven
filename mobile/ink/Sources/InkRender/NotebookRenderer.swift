import Foundation
import Metal
import QuartzCore
import InkCore

/// Draws a notebook for a camera: the visible pages, each through its layer stack, over the
/// ground colour. It owns no state about the document or the camera; both come in with every
/// call, so it can never disagree with them.
///
/// The renderer draws only when asked (the view's display link decides), so an idle notebook
/// costs nothing.
public final class NotebookRenderer {
  public let context: MetalContext
  private let factory: PageLayerFactory
  private var stacks: [PaperSpec: PageLayerRenderer] = [:]
  private let ground: RGBA
  /// View points beyond the screen edge still drawn, so a page's shadow does not pop in.
  private let overscan = 40.0

  public init(context: MetalContext, factory: PageLayerFactory? = nil, ground: RGBA = RGBA(hex: 0x1A1A1C)) throws {
    self.context = context
    self.factory = factory ?? DefaultPageLayerFactory(context: context)
    self.ground = ground
    // Build the pipelines for the stock papers now, not in the middle of the first pan.
    for template in PaperTemplate.allCases { _ = try layers(for: template.makePaper()) }
  }

  private func layers(for paper: PaperSpec) throws -> PageLayerRenderer {
    if let cached = stacks[paper] { return cached }
    let made = try factory.makeRenderer(for: paper)
    stacks[paper] = made
    return made
  }

  /// Renders one frame into the layer's next drawable. Returns false if there was nothing to
  /// draw into (no drawable, zero-sized view): the caller keeps its "needs redraw" flag.
  @discardableResult
  public func render(scene: NotebookScene, camera: Camera, into layer: CAMetalLayer) -> Bool {
    guard camera.viewport.x > 0, camera.viewport.y > 0, layer.drawableSize.width > 0,
          let drawable = layer.nextDrawable(), let commands = context.queue.makeCommandBuffer() else { return false }

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColor(red: ground.r, green: ground.g, blue: ground.b, alpha: 1)
    guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }

    var base = PageUniforms()
    base.viewport = simd2f(camera.viewport)
    base.scale = Float(camera.zoom)
    base.pixelsPerPoint = Float(layer.contentsScale)
    let margin = overscan / camera.zoom
    let visible = camera.visibleRect.insetBy(dx: -margin, dy: -margin)
    for frame in scene.layout.visibleFrames(in: visible) {
      let page = scene.pages[frame.index]
      guard let stack = try? layers(for: page.paper) else { continue }
      var geometry = base
      geometry.originInView = simd2f(camera.viewPoint(fromNotebook: frame.rect.origin))
      geometry.size = simd2f(page.size)
      stack.encode(PageRenderFrame(page: page, geometry: geometry), into: encoder)
    }
    encoder.endEncoding()
    commands.present(drawable)
    commands.commit()
    return true
  }
}
