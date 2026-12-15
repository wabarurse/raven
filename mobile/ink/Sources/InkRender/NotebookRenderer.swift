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
  private let content: PageContentResources?
  private let ringRenderer: CursorRingRenderer
  private let overlayRenderer: OverlayRenderer
  private var strokeResources: StrokeRenderResources?
  /// A tool's ring (the eraser's area) and loop (the lasso's) to draw over the pages, if it has one up.
  public var cursor: ToolCursor?
  /// The lasso's selection: the renderer hides its strokes from their page while it is lifted, draws them with its transform, and
  /// draws the box and handles over the pages.
  public var selection: SelectionState? {
    didSet { strokeResources?.selection = selection }
  }
  /// View points beyond the screen edge still drawn, so a page's shadow does not pop in.
  private let overscan = 40.0

  /// ravenh's ground (`Theme.Palette.ground`, #222224). It does not change with a page's template:
  /// ravenh darkens nothing behind a dark page, and neither does ravenink.
  public static let defaultGround = RGBA(hex: 0x222224)

  /// `content` gets a frame bracket and a chance to prepare pages about to come into view; with
  /// the stroke layer in `factory` it is the `StrokeRenderResources` (see `inkRenderer`).
  public init(context: MetalContext, factory: PageLayerFactory? = nil, content: PageContentResources? = nil, ground: RGBA = NotebookRenderer.defaultGround) throws {
    self.context = context
    self.factory = factory ?? DefaultPageLayerFactory(context: context)
    self.content = content
    self.ground = ground
    ringRenderer = try CursorRingRenderer(context: context)
    overlayRenderer = try OverlayRenderer(context: context)
    // Build the pipelines for the stock papers now, not in the middle of the first pan.
    for template in PageTemplate.all { _ = try layers(for: template.paper(pageWidth: PageSize.standard.x)) }
  }

  /// A renderer that draws paper and the strokes of `store` over it.
  public static func inkRenderer(context: MetalContext, strokes store: StrokeStore) throws -> NotebookRenderer {
    let resources = try StrokeRenderResources(context: context, store: store)
    let factory = StrokeLayerFactory(base: DefaultPageLayerFactory(context: context), resources: resources)
    let renderer = try NotebookRenderer(context: context, factory: factory, content: resources)
    renderer.strokeResources = resources
    return renderer
  }

  /// Instances the selection layer holds, buffers built and the milliseconds of the last build (the HUD and the tests).
  /// Builds the selection layer's instances now if the current selection has none (true if it did): the idle moment's work.
  @discardableResult
  public func prepareSelectionLayer() -> Bool { strokeResources?.prepareSelectionLayer() ?? false }
  public var selectionLayerInstances: Int { strokeResources?.selectionLayerInstances ?? 0 }
  public var selectionLayerBuilds: Int { strokeResources?.selectionLayerBuilds ?? 0 }
  public var selectionLayerBuildMs: Double { strokeResources?.selectionLayerBuildMs ?? 0 }

  /// What the last frame drew (strokes, segments, instances, GPU bytes).
  public var contentStatistics: ContentStatistics {
    var statistics = content?.statistics ?? ContentStatistics()
    statistics.exactUnion = context.exactUnion
    return statistics
  }

  /// Gets the pages just outside the view ready, one per call (for the idle moment after a run of
  /// frames): their buffers exist before they scroll in. True if it built one.
  @discardableResult
  public func prepareNeighbours(scene: NotebookScene, camera: Camera) -> Bool {
    guard let content else { return false }
    return content.prepare(neighbourIDs(scene: scene, camera: camera))
  }

  /// Frees the dead instances of one page (strokes erased or cut), if some page has enough of them. True if it did. The
  /// caller does this only when nothing is moving and no stroke is in progress: it costs a rewrite of one page's buffer.
  @discardableResult
  public func compactWhenIdle() -> Bool { content?.compactOnePage() ?? false }

  /// The pages within one screen height of the view, nearest the view first.
  private func neighbourIDs(scene: NotebookScene, camera: Camera) -> [PageID] {
    let view = camera.visibleRect
    let reach = view.insetBy(dx: 0, dy: -view.height)
    let inView = Set(scene.layout.visibleFrames(in: view).map { $0.index })
    let centre = view.mid.y
    return scene.layout.visibleFrames(in: reach)
      .filter { !inView.contains($0.index) }
      .sorted { abs($0.rect.mid.y - centre) < abs($1.rect.mid.y - centre) }
      .map { $0.id }
  }

  private func layers(for paper: PaperSpec) throws -> PageLayerRenderer {
    if let cached = stacks[paper] { return cached }
    let made = try factory.makeRenderer(for: paper)
    stacks[paper] = made
    return made
  }

  /// Renders one frame into the layer's next drawable. Returns false if there was nothing to
  /// draw into (no drawable, zero-sized view): the caller keeps its "needs redraw" flag.
  ///
  /// `presented` is called when the frame has reached the glass, with the time it did (the clock of
  /// `CACurrentMediaTime`, which is also the clock of touch timestamps), on an arbitrary thread; it is
  /// not called for a frame that was never shown. The pen path's touch-to-present latency is measured with it.
  @discardableResult
  public func render(scene: NotebookScene, camera: Camera, into layer: CAMetalLayer, presented: ((CFTimeInterval) -> Void)? = nil) -> Bool {
    guard camera.viewport.x > 0, camera.viewport.y > 0, layer.drawableSize.width > 0,
          let drawable = layer.nextDrawable(), let commands = context.queue.makeCommandBuffer() else { return false }
    guard encode(scene: scene, camera: camera, pixelsPerPoint: Double(layer.contentsScale), into: drawable.texture, commands: commands) else { return false }
    commands.present(drawable)
    if let presented {
      #if targetEnvironment(simulator)
      // The simulator's SDK has no presented handler: report when the GPU finished the frame instead
      // (an underestimate of touch-to-glass by the compositor's latency; the device reports the real one).
      commands.addCompletedHandler { _ in presented(CACurrentMediaTime()) }
      #else
      drawable.addPresentedHandler { d in
        if d.presentedTime > 0 { presented(d.presentedTime) }
      }
      #endif
    }
    commands.commit()
    finishFrame(scene: scene, camera: camera)
    return true
  }

  /// Renders one frame into `texture` (the viewport at `pixelsPerPoint`) and waits for it: the
  /// path the render tests and screenshots use, no layer or window needed.
  @discardableResult
  public func render(scene: NotebookScene, camera: Camera, pixelsPerPoint: Double, into texture: MTLTexture) -> Bool {
    guard camera.viewport.x > 0, camera.viewport.y > 0, let commands = context.queue.makeCommandBuffer() else { return false }
    guard encode(scene: scene, camera: camera, pixelsPerPoint: pixelsPerPoint, into: texture, commands: commands) else { return false }
    #if os(macOS)
    if texture.storageMode == .managed, let blit = commands.makeBlitCommandEncoder() {
      blit.synchronize(resource: texture)
      blit.endEncoding()
    }
    #endif
    commands.commit()
    finishFrame(scene: scene, camera: camera)
    commands.waitUntilCompleted()
    return commands.status == .completed
  }

  private func encode(scene: NotebookScene, camera: Camera, pixelsPerPoint: Double, into target: MTLTexture, commands: MTLCommandBuffer) -> Bool {
    guard let pass = context.makePass(
      color: target, clear: MTLClearColor(red: ground.r, green: ground.g, blue: ground.b, alpha: 1)) else { return false }
    guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }

    encodeScene(scene: scene, camera: camera, pixelsPerPoint: Float(pixelsPerPoint), into: encoder, overlays: true)
    encoder.endEncoding()
    return true
  }

  /// The pages in view, each through its layer stack, then (for the screen, not for a screenshot) the tools' marks.
  /// `overlays` false is a picture (a screenshot, the copy's PNG): no tool marks, and it is not a frame of the screen, so it neither
  /// starts nor ends the content's frame (the HUD's statistics and the least-recently-drawn eviction stay the screen's).
  private func encodeScene(scene: NotebookScene, camera: Camera, pixelsPerPoint: Float, into encoder: MTLRenderCommandEncoder, overlays: Bool) {
    var base = PageUniforms()
    base.viewport = simd2f(camera.viewport)
    base.scale = Float(camera.zoom)
    base.pixelsPerPoint = pixelsPerPoint
    let margin = overscan / camera.zoom
    let visible = camera.visibleRect.insetBy(dx: -margin, dy: -margin)
    if overlays { content?.beginFrame() }
    let frames = scene.layout.visibleFrames(in: visible)
    for frame in frames {
      let page = scene.pages[frame.index]
      guard let stack = try? layers(for: page.paper) else { continue }
      var geometry = base
      geometry.originInView = simd2f(camera.viewPoint(fromNotebook: frame.rect.origin))
      geometry.size = simd2f(page.size)
      let inPage = Rect(origin: visible.origin - frame.rect.origin, size: visible.size)
      stack.encode(PageRenderFrame(page: page, geometry: geometry, visibleRect: inPage), into: encoder)
    }
    guard overlays else { return }
    // The tool's ring last: over the ink, through the camera that drew the pages.
    if let ring = cursor?.ring { ringRenderer.encode(ring, camera: camera, pixelsPerPoint: pixelsPerPoint, into: encoder) }
    overlayRenderer.encode(cursor: cursor, selection: selection, layout: scene.layout, camera: camera, pixelsPerPoint: pixelsPerPoint, into: encoder)
  }

  // MARK: A picture of part of a page

  /// What `renderRegion` makes: BGRA, premultiplied, row after row from the top.
  public struct RenderedImage {
    public let width: Int
    public let height: Int
    public let bytes: [UInt8]
  }

  /// Draws `rect` (page units, clipped to the page) of page `page` offscreen through the same renderer as the screen (paper, ruling, ink, the
  /// same shaders and the same union), `pixelsPerUnit` device pixels to a page unit, on the paper colour with no tool marks and no selection
  /// lifted. The GPU work is waited for; this is called by a user action (a screenshot, a copy), never inside a frame.
  public func renderRegion(scene: NotebookScene, page: PageID, rect: Rect, pixelsPerUnit: Double) -> RenderedImage? {
    guard let frame = scene.layout.frames.first(where: { $0.id == page }), pixelsPerUnit > 0 else { return nil }
    let pageBox = Rect(origin: .zero, size: frame.rect.size)
    let lo = Vec2(max(rect.minX, 0), max(rect.minY, 0)), hi = Vec2(min(rect.maxX, pageBox.maxX), min(rect.maxY, pageBox.maxY))
    guard hi.x > lo.x, hi.y > lo.y else { return nil }
    let width = max(Int(((hi.x - lo.x) * pixelsPerUnit).rounded()), 1), height = max(Int(((hi.y - lo.y) * pixelsPerUnit).rounded()), 1)
    guard width <= 8192, height <= 8192 else { return nil }
    // The camera that puts exactly the region on the texture: one view point per device pixel.
    let camera = Camera(
      centre: frame.rect.origin + (lo + hi) / 2, zoom: Double(width) / (hi.x - lo.x), viewport: Vec2(Double(width), Double(height)))
    // A private render target read back through a blit into a shared buffer: works on every Metal device (a shared-storage render
    // target needs unified memory, which the iOS Simulator's device does not report, so the screenshot and the copy's PNG did nothing there).
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: context.pixelFormat, width: width, height: height, mipmapped: false)
    descriptor.usage = .renderTarget
    descriptor.storageMode = .private
    let rowBytes = width * 4
    guard let texture = context.device.makeTexture(descriptor: descriptor),
          let readback = context.device.makeBuffer(length: rowBytes * height, options: .storageModeShared),
          let pass = context.makePass(color: texture, clear: MTLClearColor(red: ground.r, green: ground.g, blue: ground.b, alpha: 1)),
          let commands = context.queue.makeCommandBuffer(), let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
    strokeResources?.drawsSelection = false
    encodeScene(scene: scene, camera: camera, pixelsPerPoint: 1, into: encoder, overlays: false)
    strokeResources?.drawsSelection = true
    encoder.endEncoding()
    guard let blit = commands.makeBlitCommandEncoder() else { return nil }
    blit.copy(
      from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: width, height: height, depth: 1),
      to: readback, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * height)
    blit.endEncoding()
    commands.commit()
    commands.waitUntilCompleted()
    let bytes = [UInt8](UnsafeBufferPointer(start: readback.contents().bindMemory(to: UInt8.self, capacity: rowBytes * height), count: rowBytes * height))
    return RenderedImage(width: width, height: height, bytes: bytes)
  }

  /// With the GPU busy on the frame just committed, get the next page ready (one per frame, never
  /// skipped for a page that is already in view: those were built in the frame) and close the bracket.
  private func finishFrame(scene: NotebookScene, camera: Camera) {
    content?.prepare(neighbourIDs(scene: scene, camera: camera))
    content?.endFrame()
  }
}
