import Foundation
import Metal
import InkCore

/// Mirrors `ImageParams` in ShaderSource+Images.swift field for field (48 bytes).
struct ImageParams {
  var center = SIMD2<Float>(0, 0)
  var halfSize = SIMD2<Float>(0, 0)
  var rot = SIMD2<Float>(1, 0)
  var opacity: Float = 1
  var pad: Float = 0
  /// The part of the texture that shows (a crop): x0, y0, width, height as fractions of the whole picture.
  var uvRect = SIMD4<Float>(0, 0, 1, 1)
}

/// The images' side of drawing: the textured quads of a page's images (under its ink), the lifted selection's images, the texture cache,
/// the numbers for the HUD. One instance serves every page, as the ink's resources do.
///
/// Drawing a page's images is: for each image that is not hidden by the lift and is in view, one draw call of four vertices with that
/// image's few numbers as vertex bytes and the page's uniforms (the same ones the paper and the ink use: the camera is one uniform
/// set). An image whose texture is not ready is drawn flat in a placeholder colour with its own outline, never skipped. A frame costs a
/// handful of draw calls and no buffer; dragging a lifted image changes four floats.
public final class ImageRenderResources: SelectionParticipant {
  public static let maximumResidentPages = 12

  private let images: ImageStore
  private let cache: ImageTextureCache
  private let pipeline: MTLRenderPipelineState
  private let placeholderPipeline: MTLRenderPipelineState
  private let sampler: MTLSamplerState
  private let lifted: ImageLiftedLayer
  private var frame: UInt64 = 0
  private var drawing = ContentStatistics()
  public private(set) var statistics = ContentStatistics()
  public var selection: SelectionState?
  public var drawsSelection = true
  public var liftedLayer: LiftedLayer { lifted }
  private var shown: SelectionState? { drawsSelection ? selection : nil }
  /// The flat colour of a picture whose texture has not arrived: a little lighter than dark paper, premultiplied.
  public var placeholderColor = SIMD4<Float>(0.27, 0.27, 0.29, 1)
  /// Called on the main queue when a texture arrives (a frame should draw it).
  public var onNeedsRender: (() -> Void)? {
    didSet { cache.onReady = onNeedsRender }
  }

  public init(context: MetalContext, images: ImageStore, pixels: ImagePixelSource, budget: Int = ImageTextureCache.defaultBudget, synchronous: Bool = false) throws {
    self.images = images
    cache = ImageTextureCache(device: context.device, queue: context.queue, source: pixels, budget: budget, synchronous: synchronous)
    pipeline = try context.pipeline(vertex: "imageQuadVertex", fragment: "imageFragment")
    placeholderPipeline = try context.pipeline(vertex: "imageQuadVertex", fragment: "imagePlaceholderFragment")
    let descriptor = MTLSamplerDescriptor()
    descriptor.minFilter = .linear
    descriptor.magFilter = .linear
    descriptor.mipFilter = .linear
    descriptor.maxAnisotropy = 4
    descriptor.sAddressMode = .clampToEdge
    descriptor.tAddressMode = .clampToEdge
    guard let sampler = context.device.makeSamplerState(descriptor: descriptor) else { throw MetalContext.Failure.noDevice }
    self.sampler = sampler
    lifted = ImageLiftedLayer()
    lifted.resources = self
  }

  public var textureStatistics: ImageTextureStatistics { cache.statistics }
  public var textureCache: ImageTextureCache { cache }

  // MARK: Frames

  public func beginFrame() {
    frame += 1
    drawing = ContentStatistics()
  }

  public func endFrame() {
    cache.endFrame(frame)
    let t = cache.statistics
    drawing.imageTextures = t.textures
    drawing.imageBytes = t.bytes
    drawing.imagePending = t.pending
    drawing.imageDecodeMs = t.lastDecodeMs
    statistics = drawing
  }

  /// Gets the textures of the images of the pages in `ids` (just outside the view) started, and their image lists read, one page per call.
  @discardableResult
  public func prepare(_ ids: [PageID]) -> Bool {
    images.prefetch(ids)
    for id in ids where images.isLoaded(id) {
      let list = images.images(on: id)
      if list.isEmpty { continue }
      let wanted = list.map { (id: $0.asset, ceiling: ImageTextureCache.ceilingTier(pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight)) }
      if cache.warm(wanted, frame: frame) { return true }
    }
    return false
  }

  public func compactOnePage() -> Bool { false }

  /// A picture is wanted at a resolution (a screenshot, a test): the textures of these items are asked for at that tier.
  public func warm(_ items: [ImageItem]) {
    _ = cache.warm(items.map { (id: $0.asset, ceiling: ImageTextureCache.ceilingTier(pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight)) }, frame: frame)
  }

  // MARK: Drawing

  /// The images of one page, bottom first, then the lifted selection's images if it is on this page: all under the page's ink.
  public func encode(page: Page, geometry: PageUniforms, visible: Rect, into encoder: MTLRenderCommandEncoder) {
    images.ensureLoaded(page.id)
    let list = images.images(on: page.id)
    let hidden = shown?.hidden(.images, on: page.id) ?? []
    let cropping = shown?.cropSession.flatMap { $0.page == page.id ? $0 : nil }
    for item in list where !hidden.contains(item.id.raw) {
      if let cropping, cropping.original.id == item.id {
        // Being cropped: the whole picture dimmed, the window bright over it.
        draw(cropping.whole, uniforms: geometry, liftScale: 1, opacity: 0.35, into: encoder)
        draw(cropping.shown, uniforms: geometry, liftScale: 1, into: encoder)
        continue
      }
      guard item.bounds.intersects(visible) else { continue }
      draw(item, uniforms: geometry, liftScale: 1, into: encoder)
    }
    if let state = shown, state.isLifted, (state.targetPage ?? state.selection?.page) == page.id {
      lifted.prepare(for: state)
      lifted.encode(state: state, geometry: geometry, into: encoder)
    }
  }

  /// One image through `uniforms` (the page's, with the lift's transform in them when it is a lifted one).
  func draw(_ item: ImageItem, uniforms: PageUniforms, liftScale: Double, opacity: Float = 1, into encoder: MTLRenderCommandEncoder) {
    var u = uniforms
    var params = ImageParams()
    params.opacity = opacity
    params.uvRect = SIMD4<Float>(Float(item.crop.x0), Float(item.crop.y0), Float(item.crop.width), Float(item.crop.height))
    params.center = SIMD2<Float>(Float(item.center.x), Float(item.center.y))
    params.halfSize = SIMD2<Float>(Float(item.width / 2), Float(item.height / 2))
    params.rot = SIMD2<Float>(Float(cos(item.angle)), Float(sin(item.angle)))
    // How many device pixels the picture's longer side covers: the tier of texture worth having.
    let pixels = item.fullWidth * max(1, Double(item.pixelHeight) / Double(item.pixelWidth)) * Double(u.scale) * Double(u.pixelsPerPoint) * liftScale
    let ceiling = ImageTextureCache.ceilingTier(pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight)
    let texture = cache.texture(for: item.asset, wantTier: ImageTextureCache.tier(forPixels: pixels), ceiling: ceiling, frame: frame)
    drawing.images += 1
    if let texture {
      encoder.setRenderPipelineState(pipeline)
      encoder.setFragmentTexture(texture, index: 0)
      encoder.setFragmentSamplerState(sampler, index: 0)
    } else {
      u.ink = placeholderColor
      encoder.setRenderPipelineState(placeholderPipeline)
      drawing.imagePlaceholders += 1
    }
    encoder.setVertexBytes(&u, length: MemoryLayout<PageUniforms>.stride, index: 0)
    encoder.setFragmentBytes(&u, length: MemoryLayout<PageUniforms>.stride, index: 0)
    encoder.setVertexBytes(&params, length: MemoryLayout<ImageParams>.stride, index: 1)
    encoder.setFragmentBytes(&params, length: MemoryLayout<ImageParams>.stride, index: 1)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
  }
}

/// The image kind's lifted layer: the lifted selection's images, drawn with the one transform uniform at their kind's place in the page
/// (above the page's other images, under its ink). It builds nothing on the GPU (an image is a handful of numbers and a texture the
/// cache already has), so a lift is a hide and a draw call, and a drag changes four floats however many images move.
final class ImageLiftedLayer: LiftedLayer {
  let kind = PageItemKind.images
  weak var resources: ImageRenderResources?
  private(set) var items: [ImageItem] = []
  private var builtRevision = -1
  private(set) var builds = 0
  let buildMs = 0.0
  var instanceCount: Int { items.count }
  var gpuBytes: Int { 0 }

  func needsBuild(for state: SelectionState) -> Bool { state.layerRevision != builtRevision }

  /// Takes the images of the selection as they are now (the layer's base carries what the drops since moved them by).
  @discardableResult
  func prepare(for state: SelectionState) -> Bool {
    guard state.layerRevision != builtRevision else { return false }
    builtRevision = state.layerRevision
    items = state.selection?.imageSets.flatMap { $0.images } ?? []
    resources?.warm(items)
    guard !items.isEmpty else { return false }
    builds += 1
    return true
  }

  @discardableResult
  func encode(state: SelectionState, geometry: PageUniforms, into encoder: MTLRenderCommandEncoder) -> Int {
    guard state.isLifted, !items.isEmpty, let resources else { return 0 }
    var u = geometry
    u.applyLift(of: state)
    let scale = state.layerBase.then(state.transform).scale
    for item in items { resources.draw(item, uniforms: u, liftScale: scale, into: encoder) }
    return items.count
  }
}

/// Decorator: draws the wrapped layer (the paper, its ruling, its shadow), then the page's images over it, in the same pass with the same
/// page uniforms. The stroke decorator is wrapped around this one, so ink is always over images.
public final class ImageLayerDecorator: PageLayerRenderer {
  private let wrapped: PageLayerRenderer
  private let resources: ImageRenderResources

  public init(wrapping wrapped: PageLayerRenderer, resources: ImageRenderResources) {
    self.wrapped = wrapped
    self.resources = resources
  }

  public func encode(_ frame: PageRenderFrame, into encoder: MTLRenderCommandEncoder) {
    wrapped.encode(frame, into: encoder)
    resources.encode(page: frame.page, geometry: frame.geometry, visible: frame.visibleRect, into: encoder)
  }
}

public struct ImageLayerFactory: PageLayerFactory {
  public let base: PageLayerFactory
  public let resources: ImageRenderResources

  public init(base: PageLayerFactory, resources: ImageRenderResources) {
    self.base = base
    self.resources = resources
  }

  public func makeRenderer(for paper: PaperSpec) throws -> PageLayerRenderer {
    ImageLayerDecorator(wrapping: try base.makeRenderer(for: paper), resources: resources)
  }
}
