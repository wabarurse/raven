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
  /// The kinds of content that take part in the lasso's lift (the ink, the images): their resources and lifted layers.
  private var participants: [SelectionParticipant] = []
  /// A tool's ring (the eraser's area) and loop (the lasso's) to draw over the pages, if it has one up.
  public var cursor: ToolCursor?
  /// The lasso's selection: every registered kind hides its lifted items from their page while it is lifted and draws them with its
  /// transform; the renderer draws the box and handles over the pages.
  public var selection: SelectionState? {
    didSet { for participant in participants { participant.selection = selection } }
  }
  /// The lifted layers of the registered kinds, bottom of the page first.
  public var liftedLayers: [LiftedLayer] { participants.map { $0.liftedLayer } }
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
    renderer.register(resources)
    return renderer
  }

  /// A renderer that draws paper, then (for a PDF page) the PDF over it, then the images of `content.images`, then the strokes over those. `pixels` is
  /// where the images' pixels come from (the notebook's asset files in the app, a formula in a test) and `pdf` where the PDF pages' do (nil: a PDF
  /// page shows as white paper). `draft` is a store drawn over the ink of every page and outside the lasso, the undo stack and the file.
  public static func contentRenderer(
    context: MetalContext, content: PageContent, pixels: ImagePixelSource, pdf: PDFPageRasterizer? = nil, textureBudget: Int = ImageTextureCache.defaultBudget,
    pdfBudget: Int = PDFTextureCache.defaultBudget, synchronousImages: Bool = false, synchronousPDF: Bool = false, draft: StrokeStore? = nil
  ) throws -> NotebookRenderer {
    let ink = try StrokeRenderResources(context: context, store: content.strokes)
    let pictures = try ImageRenderResources(context: context, images: content.images, pixels: pixels, budget: textureBudget, synchronous: synchronousImages)
    var base: PageLayerFactory = DefaultPageLayerFactory(context: context)
    var parts: [PageContentResources] = [pictures, ink]
    var documents: PDFRenderResources?
    if let pdf {
      let resources = try PDFRenderResources(context: context, rasterizer: pdf, budget: pdfBudget, synchronous: synchronousPDF)
      base = PDFLayerFactory(base: base, resources: resources)
      // The PDF's rasters are asked for first: they are what a page is made of.
      parts.insert(resources, at: 0)
      documents = resources
    }
    var layers: PageLayerFactory = StrokeLayerFactory(base: ImageLayerFactory(base: base, resources: pictures), resources: ink)
    // A draft (an answer waiting to be kept: `InkAsk`) is a store of its own, drawn over each page's ink through its own buffers, so the page's ink
    // is never rebuilt for it and nothing of it is in the notebook. It takes no part in the lasso's lift.
    if let draft {
      let resources = try StrokeRenderResources(context: context, store: draft)
      layers = StrokeLayerFactory(base: layers, resources: resources)
      parts.append(resources)
    }
    // The images come first in everything that visits the kinds (their pages are prepared before the ink's, as they are drawn before it).
    let renderer = try NotebookRenderer(context: context, factory: layers, content: CompositePageContent(parts))
    renderer.register(pictures)
    renderer.register(ink)
    renderer.imageResources = pictures
    renderer.pdfResources = documents
    return renderer
  }

  /// The PDF pages' resources (the texture cache's numbers, the callback for a texture that has arrived), if this renderer draws PDF pages.
  public private(set) var pdfResources: PDFRenderResources?
  /// The view's centre when the neighbours were last asked for (the direction the view moves).
  private var lastNeighbourCentre: Double?

  /// The images' resources (the texture cache's numbers, the callback for a texture that has arrived), if this renderer draws images.
  public private(set) var imageResources: ImageRenderResources?

  /// Called on the main queue when something drawn is ready that was not (an image's texture): a frame should be drawn.
  public var onContentReady: (() -> Void)? {
    didSet {
      imageResources?.onNeedsRender = onContentReady
      pdfResources?.onNeedsRender = onContentReady
    }
  }

  /// Registers a kind of content that takes part in the lift: its lifted layer is prepared at the idle moment and counted in the HUD.
  /// (The kind's page layer, which draws the page's own items and calls the layer, is in the factory.)
  public func register(_ participant: SelectionParticipant) {
    participants.append(participant)
    participant.selection = selection
  }

  /// Builds the lifted layers' instances now for the current selection where they have none (true if one did): the idle moment's work.
  @discardableResult
  public func prepareSelectionLayer() -> Bool {
    guard let selection else { return false }
    var built = false
    for layer in liftedLayers where layer.prepare(for: selection) { built = true }
    return built
  }
  /// What the lifted layers hold, buffers built and the milliseconds of the last builds (the HUD and the tests).
  public var selectionLayerInstances: Int { liftedLayers.reduce(0) { $0 + $1.instanceCount } }
  public var selectionLayerBuilds: Int { liftedLayers.reduce(0) { $0 + $1.builds } }
  public var selectionLayerBuildMs: Double { liftedLayers.reduce(0) { $0 + $1.buildMs } }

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
    pdfResources?.pages = scene.pages
    let ahead = pdfResources?.prepare(pdfAheadIDs(scene: scene, camera: camera)) ?? false
    return content.prepare(neighbourIDs(scene: scene, camera: camera)) || ahead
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

  /// The pages whose PDF whole-page raster is asked for ahead of the view: one screen around it, and while the view moves two screens ahead in
  /// the direction it moves, the pages ahead first (a fling outran the scanned pages' rasters, 40-60 ms each, and showed them white). Only the
  /// PDF's cheap whole rasters look that far; the ink and the pictures keep one screen.
  private func pdfAheadIDs(scene: NotebookScene, camera: Camera) -> [PageID] {
    let view = camera.visibleRect
    let centre = view.mid.y
    let moved = lastNeighbourCentre.map { centre - $0 } ?? 0
    lastNeighbourCentre = centre
    let direction: Double = abs(moved) > 1e-6 ? (moved > 0 ? 1 : -1) : 0
    let above = view.height * (direction < 0 ? 2 : 1), below = view.height * (direction > 0 ? 2 : 1)
    let reach = Rect(x: view.minX, y: view.minY - above, width: view.width, height: view.height + above + below)
    let inView = Set(scene.layout.visibleFrames(in: view).map { $0.index })
    // Ahead counts as half the distance: the pages coming into view are asked for before the ones left behind.
    func rank(_ y: Double) -> Double { let d = y - centre; return direction != 0 && d * direction > 0 ? abs(d) / 2 : abs(d) }
    return scene.layout.visibleFrames(in: reach)
      .filter { !inView.contains($0.index) && scene.pages[$0.index].background.isPDF }
      .sorted { rank($0.rect.mid.y) < rank($1.rect.mid.y) }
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
    pdfResources?.pages = scene.pages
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

  /// A picture submitted to the GPU and not waited for: `finish` (any thread) waits for it and reads the pixels back.
  public final class PendingImage {
    public let width: Int
    public let height: Int
    private let commands: MTLCommandBuffer
    private let readback: MTLBuffer

    init(width: Int, height: Int, commands: MTLCommandBuffer, readback: MTLBuffer) {
      self.width = width
      self.height = height
      self.commands = commands
      self.readback = readback
    }

    /// Waits for the GPU (a no-op when it is done) and copies the pixels out. Safe on any thread.
    public func finish() -> RenderedImage {
      commands.waitUntilCompleted()
      let count = width * 4 * height
      let bytes = [UInt8](UnsafeBufferPointer(start: readback.contents().bindMemory(to: UInt8.self, capacity: count), count: count))
      return RenderedImage(width: width, height: height, bytes: bytes)
    }
  }

  /// Draws `rect` (page units, clipped to the page) of page `page` offscreen through the same renderer as the screen (paper, ruling, ink, the
  /// same shaders and the same union), `pixelsPerUnit` device pixels to a page unit, on the paper colour with no tool marks and no selection
  /// lifted. The GPU work is waited for; this is called by a user action (a screenshot, a copy), never inside a frame.
  public func renderRegion(scene: NotebookScene, page: PageID, rect: Rect, pixelsPerUnit: Double) -> RenderedImage? {
    submitRegion(scene: scene, page: page, rect: rect, pixelsPerUnit: pixelsPerUnit)?.finish()
  }

  /// The same picture, submitted to the GPU and not waited for: the encoding of the scene (main thread) is all the caller pays; the wait and
  /// the readback are `PendingImage.finish`, on any thread. Used where the user must not feel a hitch (the copy of a selection).
  public func submitRegion(scene: NotebookScene, page: PageID, rect: Rect, pixelsPerUnit: Double) -> PendingImage? {
    submitRegion(scene: scene, page: page, rect: rect, pixelsPerUnit: pixelsPerUnit, showingSelection: false)
  }

  /// `showingSelection` true draws the lifted selection as the screen does (its items hidden from their page, drawn with the transform):
  /// the tests' view of a frame without a drawable.
  func submitRegion(scene: NotebookScene, page: PageID, rect: Rect, pixelsPerUnit: Double, showingSelection: Bool) -> PendingImage? {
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
    if !showingSelection { for participant in participants { participant.drawsSelection = false } }
    encodeScene(scene: scene, camera: camera, pixelsPerPoint: 1, into: encoder, overlays: false)
    for participant in participants { participant.drawsSelection = true }
    encoder.endEncoding()
    guard let blit = commands.makeBlitCommandEncoder() else { return nil }
    blit.copy(
      from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: width, height: height, depth: 1),
      to: readback, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * height)
    blit.endEncoding()
    commands.commit()
    return PendingImage(width: width, height: height, commands: commands, readback: readback)
  }

  /// With the GPU busy on the frame just committed, get the next page ready (one per frame, never
  /// skipped for a page that is already in view: those were built in the frame) and close the bracket.
  private func finishFrame(scene: NotebookScene, camera: Camera) {
    pdfResources?.prepare(pdfAheadIDs(scene: scene, camera: camera))
    content?.prepare(neighbourIDs(scene: scene, camera: camera))
    content?.endFrame()
  }
}
