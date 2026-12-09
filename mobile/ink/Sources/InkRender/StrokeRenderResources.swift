import Foundation
import Metal
import InkCore

/// What the notebook renderer asks of whatever draws content that is not paper: a frame bracket for
/// statistics and eviction, a chance to get ready for pages about to scroll into view, and the
/// numbers for the HUD.
public protocol PageContentResources: AnyObject {
  func beginFrame()
  func endFrame()
  /// Builds what the pages in `ids` will need, at most one page per call; true if it built one.
  @discardableResult func prepare(_ ids: [PageID]) -> Bool
  var statistics: ContentStatistics { get }
}

/// The ink renderer's shared state: the pipelines, and one `PageStrokeBuffers` per page that has
/// been drawn recently, created the first time the page is in (or near) view and never for pages
/// that are not (opening a 200-page notebook builds nothing). It listens to the `StrokeStore`, so a
/// change on a page marks only that page's buffers.
///
/// Memory: about 0.4 MB of GPU buffer per 1 000 strokes of nine segments (44 bytes a segment, plus
/// 25 % growth room), at most `maximumResidentPages` pages at a time, least recently drawn out first.
public final class StrokeRenderResources: PageContentResources, StrokeStoreObserver {
  public static let maximumResidentPages = 12

  private let device: MTLDevice
  private let store: StrokeStore
  let allSegments: MTLRenderPipelineState
  let listedSegments: MTLRenderPipelineState
  private var pages: [PageID: PageStrokeBuffers] = [:]
  private let liveBuffer: LiveStrokeBuffer
  private var frame: UInt64 = 0
  private var drawing = ContentStatistics()
  public private(set) var statistics = ContentStatistics()

  public init(context: MetalContext, store: StrokeStore) throws {
    device = context.device
    self.store = store
    allSegments = try context.pipeline(vertex: "strokeSegmentVertex", fragment: "strokeSegmentFragment", writesUnion: true)
    listedSegments = try context.pipeline(vertex: "strokeSegmentIndexedVertex", fragment: "strokeSegmentFragment", writesUnion: true)
    liveBuffer = LiveStrokeBuffer(device: context.device)
    store.observers.add(self)
  }

  // MARK: Store changes

  public func strokeStore(_ store: StrokeStore, page: PageID, didChange change: StrokeChange) {
    guard let buffers = pages[page] else { return }
    switch change {
    case .live:
      break   // the live stroke has its own buffer, never the page's
    case .appended, .loaded:
      break   // written at the tail by the next `update`
    case .extended(let index, let nodesBefore):
      // A live stroke grows at the tail of the page. A dot turning into a chain changes its own
      // instance, and a stroke in the middle shifts everything after it: rebuild those.
      if nodesBefore == 1 || index != (store.strokes(on: page)?.count ?? 0) - 1 { buffers.isStale = true }
    default:
      buffers.isStale = true
    }
  }

  // MARK: Frames

  public func beginFrame() {
    frame += 1
    drawing = ContentStatistics()
  }

  public func endFrame() {
    if pages.count > Self.maximumResidentPages {
      let evictable = pages.filter { $0.value.lastUsedFrame != frame }.sorted { $0.value.lastUsedFrame < $1.value.lastUsedFrame }
      for (id, _) in evictable.prefix(pages.count - Self.maximumResidentPages) { pages.removeValue(forKey: id) }
    }
    drawing.residentPages = pages.count
    drawing.gpuBytes = pages.values.reduce(0) { $0 + $1.gpuBytes }
    statistics = drawing
  }

  @discardableResult
  public func prepare(_ ids: [PageID]) -> Bool {
    // Pages of a notebook opened from disk are read on a background queue, ahead of the view.
    store.prefetch(ids)
    for id in ids {
      guard store.isLoaded(id), let strokes = store.strokes(on: id), strokes.count > 0 else { continue }
      if let existing = pages[id], !existing.isStale, existing.instances != nil { continue }
      let buffers = pages[id] ?? PageStrokeBuffers(device: device)
      pages[id] = buffers
      buffers.update(from: strokes)
      buffers.lastUsedFrame = frame
      return true
    }
    return false
  }

  // MARK: Drawing

  /// Encodes the ink of one page. Always draws every segment that can be seen: what is missing from
  /// the GPU is built here, on the spot, rather than skipped (a frame never shows paper without
  /// ink, at the cost of one slow frame when a page arrives unprepared).
  func encode(page: Page, geometry: PageUniforms, visible: Rect, into encoder: MTLRenderCommandEncoder) {
    // A page in view is read now if the background load has not got to it: a slow frame, never one without ink.
    store.ensureLoaded(page.id)
    if let strokes = store.strokes(on: page.id), strokes.count > 0 {
      encodeCommitted(strokes, page: page, geometry: geometry, visible: visible, into: encoder)
    }
    encodeLive(on: page, geometry: geometry, into: encoder)
  }

  /// The stroke being drawn, from its own small buffer (never the page's: its last instance would
  /// keep the "last segment" flag and bead at every extension, and its tail is replaced every
  /// update). Same pipeline and same instance data as a committed stroke, drawn after every
  /// committed one, which is where pen-up puts it, so folding it into the page changes no pixel.
  private func encodeLive(on page: Page, geometry: PageUniforms, into encoder: MTLRenderCommandEncoder) {
    guard let live = store.live, live.page == page.id, let buffer = liveBuffer.write(live) else { return }
    var uniforms = geometry
    encoder.setRenderPipelineState(allSegments)
    encoder.setVertexBytes(&uniforms, length: MemoryLayout<PageUniforms>.stride, index: 0)
    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PageUniforms>.stride, index: 0)
    encoder.setVertexBuffer(buffer, offset: 0, index: 1)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: liveBuffer.instanceCount)
    drawing.instancesDrawn += liveBuffer.instanceCount
    drawing.liveSegments += liveBuffer.instanceCount
  }

  private func encodeCommitted(_ strokes: PageStrokes, page: Page, geometry: PageUniforms, visible: Rect, into encoder: MTLRenderCommandEncoder) {
    let buffers = pages[page.id] ?? PageStrokeBuffers(device: device)
    pages[page.id] = buffers
    buffers.update(from: strokes)
    buffers.lastUsedFrame = frame
    drawing.strokes += strokes.count
    drawing.segments += buffers.instanceCount
    guard let instances = buffers.instances, buffers.instanceCount > 0 else { return }

    var uniforms = geometry
    let listed = buffers.window(for: strokes, pageSize: page.size, visible: visible)
    let count = listed ? buffers.indexCount : buffers.instanceCount
    guard count > 0 else { return }
    encoder.setRenderPipelineState(listed ? listedSegments : allSegments)
    encoder.setVertexBytes(&uniforms, length: MemoryLayout<PageUniforms>.stride, index: 0)
    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PageUniforms>.stride, index: 0)
    encoder.setVertexBuffer(instances, offset: 0, index: 1)
    if listed { encoder.setVertexBuffer(buffers.index, offset: 0, index: 2) }
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    drawing.instancesDrawn += count
  }
}

/// Decorator: draws the wrapped layer (the paper, its ruling, its shadow), then the page's strokes
/// over it, in the same pass with the same page uniforms. One instance serves every page; the
/// page's strokes are found by `frame.page.id`.
public final class StrokeLayerDecorator: PageLayerRenderer {
  private let wrapped: PageLayerRenderer
  private let resources: StrokeRenderResources

  public init(wrapping wrapped: PageLayerRenderer, resources: StrokeRenderResources) {
    self.wrapped = wrapped
    self.resources = resources
  }

  public func encode(_ frame: PageRenderFrame, into encoder: MTLRenderCommandEncoder) {
    wrapped.encode(frame, into: encoder)
    resources.encode(page: frame.page, geometry: frame.geometry, visible: frame.visibleRect, into: encoder)
  }
}

/// Decorator over a factory: whatever stack the base factory builds for a paper gets the stroke
/// layer on top.
public struct StrokeLayerFactory: PageLayerFactory {
  public let base: PageLayerFactory
  public let resources: StrokeRenderResources

  public init(base: PageLayerFactory, resources: StrokeRenderResources) {
    self.base = base
    self.resources = resources
  }

  public func makeRenderer(for paper: PaperSpec) throws -> PageLayerRenderer {
    StrokeLayerDecorator(wrapping: try base.makeRenderer(for: paper), resources: resources)
  }
}
