import Foundation
import Metal
import InkCore

/// Mirrors `PDFQuadParams` in ShaderSource+PDF.swift field for field (32 bytes).
struct PDFQuadParams {
  /// x0, y0, x1, y1 in page units.
  var rect = SIMD4<Float>(0, 0, 0, 0)
  /// u0, v0, u1, v1.
  var uv = SIMD4<Float>(0, 0, 1, 1)
}

/// The PDF's side of drawing: for each PDF page in view, its whole-page raster and the tiles of the zoom in view, as textured quads, drawn
/// between the page's paper and its images. A page is never blank: the white paper is under, then the whole-page raster, then the best
/// tiles that are ready (see `PDFTilePlanner`: the sharp ones, else a coarser or finer level's, else nothing and the whole raster shows).
///
/// A frame costs a handful of draw calls (the whole page and at most a few dozen tiles, each four vertices and 32 bytes) and no buffer; the
/// rasterising is the cache's, off the main thread. One instance serves every page, as the ink's and the images' resources do.
public final class PDFRenderResources: PageContentResources {
  private let cache: PDFTextureCache
  private let rasterizer: PDFPageRasterizer
  private let pipeline: MTLRenderPipelineState
  private let sampler: MTLSamplerState
  private var frame: UInt64 = 0
  private var drawing = ContentStatistics()
  private var whiteFrames = 0
  /// The pixels the glass last showed per page unit (the neighbours' whole rasters are made at the size that density needs).
  private var lastDensity = 0.0
  public private(set) var statistics = ContentStatistics()
  /// The notebook's pages (the renderer sets them before it draws or prepares): `prepare` is given page ids and finds their PDF pages here.
  public var pages: [Page] = []
  /// The whole rasters of pages just outside the view wait behind everything the view itself needs.
  static let neighbourPriority = 1000.0

  /// Called on the main queue when a texture arrives (a frame should draw it).
  public var onNeedsRender: (() -> Void)? {
    didSet { cache.onReady = onNeedsRender }
  }

  public init(context: MetalContext, rasterizer: PDFPageRasterizer, budget: Int = PDFTextureCache.defaultBudget, synchronous: Bool = false) throws {
    self.rasterizer = rasterizer
    cache = PDFTextureCache(device: context.device, queue: context.queue, source: rasterizer, budget: budget, synchronous: synchronous)
    pipeline = try context.pipeline(vertex: "pdfQuadVertex", fragment: "pdfFragment")
    let descriptor = MTLSamplerDescriptor()
    descriptor.minFilter = .linear
    descriptor.magFilter = .linear
    descriptor.mipFilter = .linear
    descriptor.maxAnisotropy = 4
    descriptor.sAddressMode = .clampToEdge
    descriptor.tAddressMode = .clampToEdge
    guard let sampler = context.device.makeSamplerState(descriptor: descriptor) else { throw MetalContext.Failure.noDevice }
    self.sampler = sampler
  }

  public var textureCache: PDFTextureCache { cache }
  public var textureStatistics: PDFTextureStatistics { cache.statistics }

  // MARK: Frames

  public func beginFrame() {
    frame += 1
    drawing = ContentStatistics()
    cache.beginFrame()
  }

  public func endFrame() {
    cache.endFrame(frame)
    let t = cache.statistics
    drawing.pdfTextures = t.textures
    drawing.pdfBytes = t.bytes
    drawing.pdfPending = t.pending
    drawing.pdfWaiting = t.waiting
    drawing.pdfRasterMs = t.lastRasterMs
    drawing.pdfFailures = t.failures
    drawing.pdfRasters = t.rasters
    drawing.pdfEvictions = t.evictions
    drawing.pdfPeakBytes = t.peakBytes
    if drawing.pdfBlankPages > 0 { whiteFrames += 1 }
    drawing.pdfWhiteFrames = whiteFrames
    statistics = drawing
  }

  /// Asks for the whole raster of the PDF pages in `ids` (the pages just outside the view) that have none, without drawing. True if it queued one
  /// that was not queued already (so an idle loop that calls it again and again stops when everything is asked for).
  @discardableResult
  public func prepare(_ ids: [PageID]) -> Bool {
    var asked = false
    for (rank, id) in ids.enumerated() {
      guard let page = pages.first(where: { $0.id == id }), let ref = page.background.pdfPage else { continue }
      let key = PDFTextureKey.whole(ref)
      if cache.hasTexture(key) { cache.keep(key); continue }
      if cache.isPending(key) || cache.isFailed(key) { continue }
      if let until = prefetchPausedUntil, ProcessInfo.processInfo.systemUptime < until { continue }
      let job = wholeJob(ref, size: page.size, density: lastDensity)
      // Only into free room: a neighbour that does not fit would be evicted at the frame's end (it is not drawn) and asked for again.
      guard cache.hasRoom(forBytes: PDFTileScheme.textureBytes(width: job.pixelWidth, height: job.pixelHeight)) else { continue }
      cache.want(job, tile: nil, priority: Self.neighbourPriority + Double(rank))
      asked = true
    }
    return asked
  }

  public func compactOnePage() -> Bool { false }

  /// After a memory warning the neighbours are not rastered again for this long (they would fill the memory just freed).
  static let prefetchPause: TimeInterval = 10
  private var prefetchPausedUntil: TimeInterval?

  /// A memory warning: every texture the last frame did not draw goes, and the neighbours' whole pages are not asked for again for a while.
  public func purge() {
    cache.purge()
    prefetchPausedUntil = ProcessInfo.processInfo.systemUptime + Self.prefetchPause
  }

  /// The notebook left the screen: every texture goes (they are rastered again if it comes back).
  public func releaseAll() { cache.removeAll() }

  // MARK: Drawing

  /// One PDF page: its whole raster, then its tiles. Nothing for a page that is not a PDF page.
  public func encode(page: Page, geometry: PageUniforms, visible: Rect, into encoder: MTLRenderCommandEncoder) {
    guard let ref = page.background.pdfPage else { return }
    drawing.pdfPages += 1
    let density = Double(geometry.scale) * Double(geometry.pixelsPerPoint)
    lastDensity = density
    cache.want(wholeJob(ref, size: page.size, density: density), tile: nil, priority: 0)
    var plan = self.plan(ref, page.size, density, visible)
    for (rank, tile) in plan.wanted.enumerated() { cache.want(tileJob(ref, size: page.size, tile: tile), tile: tile, priority: 1 + Double(rank)) }
    // A synchronous cache (a test) has made what was asked for by now: plan again with it.
    if cache.isSynchronous, !plan.wanted.isEmpty { plan = self.plan(ref, page.size, density, visible) }

    encoder.setRenderPipelineState(pipeline)
    encoder.setFragmentSamplerState(sampler, index: 0)
    if let texture = cache.texture(.whole(ref), frame: frame) {
      draw(texture, rect: Rect(origin: .zero, size: page.size), uv: SIMD4<Float>(0, 0, 1, 1), geometry: geometry, into: encoder)
    }
    var showsPDF = cache.hasTexture(.whole(ref))
    for tile in plan.draw {
      guard let texture = cache.texture(PDFTextureKey(page: ref, tile: tile), frame: frame), let core = tile.clippedCore(pageSize: page.size) else { continue }
      draw(texture, rect: core, uv: Self.uv(of: core, in: tile), geometry: geometry, into: encoder)
      drawing.pdfTilesDrawn += 1
      showsPDF = true
    }
    if !showsPDF { drawing.pdfBlankPages += 1 }
    drawing.pdfFallbacks += plan.fallbacks
  }

  private func plan(_ ref: PDFPageRef, _ size: Vec2, _ density: Double, _ visible: Rect) -> PDFTilePlan {
    PDFTilePlanner.plan(pageSize: size, density: density, visible: visible) { [cache] in cache.hasTexture(PDFTextureKey(page: ref, tile: $0)) }
  }

  /// The part of a tile's texture that shows `core` (the tile's middle, cut by the page's edge): the gutter is not shown.
  static func uv(of core: Rect, in tile: PDFTileKey) -> SIMD4<Float> {
    let full = tile.core
    let g = Double(PDFTileScheme.gutter), side = Double(PDFTileScheme.tileSize), texture = Double(PDFTileScheme.textureSize)
    func coordinate(_ position: Double, from low: Double) -> Float { Float((g + (position - low) / tile.span * side) / texture) }
    return SIMD4<Float>(
      coordinate(core.minX, from: full.minX), coordinate(core.minY, from: full.minY),
      coordinate(core.maxX, from: full.minX), coordinate(core.maxY, from: full.minY))
  }

  private func draw(_ texture: MTLTexture, rect: Rect, uv: SIMD4<Float>, geometry: PageUniforms, into encoder: MTLRenderCommandEncoder) {
    var u = geometry
    var params = PDFQuadParams()
    params.rect = SIMD4<Float>(Float(rect.minX), Float(rect.minY), Float(rect.maxX), Float(rect.maxY))
    params.uv = uv
    encoder.setFragmentTexture(texture, index: 0)
    encoder.setVertexBytes(&u, length: MemoryLayout<PageUniforms>.stride, index: 0)
    encoder.setFragmentBytes(&u, length: MemoryLayout<PageUniforms>.stride, index: 0)
    encoder.setVertexBytes(&params, length: MemoryLayout<PDFQuadParams>.stride, index: 1)
    encoder.setFragmentBytes(&params, length: MemoryLayout<PDFQuadParams>.stride, index: 1)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
  }

  // MARK: Jobs

  private func wholeJob(_ ref: PDFPageRef, size: Vec2, density: Double) -> PDFRasterJob {
    let pixels = PDFTileScheme.wholePagePixels(pageSize: size, longSide: PDFTileScheme.wholePageLongSide(forDensity: density, pageSize: size))
    return PDFRasterJob(page: ref, pageSize: size, region: Rect(origin: .zero, size: size), pixelWidth: pixels.width, pixelHeight: pixels.height)
  }

  private func tileJob(_ ref: PDFPageRef, size: Vec2, tile: PDFTileKey) -> PDFRasterJob {
    PDFRasterJob(page: ref, pageSize: size, region: tile.rasterRegion, pixelWidth: PDFTileScheme.textureSize, pixelHeight: PDFTileScheme.textureSize)
  }
}

/// Decorator: draws the wrapped layer (the paper, its shadow), then the page's PDF over it if the page is a PDF page, in the same pass with
/// the same page uniforms. The image decorator is wrapped around this one and the stroke decorator around that, so images are over the PDF and
/// ink over both. Every page's stack has it (it does nothing for a page that is not a PDF page): the stack is keyed by paper, and a PDF page's
/// paper is the white sheet any page may have.
public final class PDFLayerDecorator: PageLayerRenderer {
  private let wrapped: PageLayerRenderer
  private let resources: PDFRenderResources

  public init(wrapping wrapped: PageLayerRenderer, resources: PDFRenderResources) {
    self.wrapped = wrapped
    self.resources = resources
  }

  public func encode(_ frame: PageRenderFrame, into encoder: MTLRenderCommandEncoder) {
    wrapped.encode(frame, into: encoder)
    resources.encode(page: frame.page, geometry: frame.geometry, visible: frame.visibleRect, into: encoder)
  }
}

public struct PDFLayerFactory: PageLayerFactory {
  public let base: PageLayerFactory
  public let resources: PDFRenderResources

  public init(base: PageLayerFactory, resources: PDFRenderResources) {
    self.base = base
    self.resources = resources
  }

  public func makeRenderer(for paper: PaperSpec) throws -> PageLayerRenderer {
    PDFLayerDecorator(wrapping: try base.makeRenderer(for: paper), resources: resources)
  }
}
