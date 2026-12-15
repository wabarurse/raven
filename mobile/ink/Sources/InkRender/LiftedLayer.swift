import Foundation
import Metal
import InkCore

/// One kind of content's picture of a lifted selection. While a selection is lifted its items leave their page (the kind's own draw
/// list hides them) and this layer draws them instead, with the ONE transform the selection state carries: the same four numbers in
/// the page uniforms for every kind, so a mixed selection of strokes and images moves with one uniform per layer and a frame of a drag
/// costs the same however many items it holds.
///
/// The renderer asks each registered layer to `prepare` at the idle moment (a lift is then a hide and a draw call, never a build);
/// the page layer of the kind calls `encode` at the kind's place in the page (images under the page's ink, ink over it).
public protocol LiftedLayer: AnyObject {
  /// The kind of item this layer draws.
  var kind: PageItemKind { get }
  /// Whether `prepare` would build (the state's selection changed since).
  func needsBuild(for state: SelectionState) -> Bool
  /// Brings the layer up to date with the selection; true if it built something.
  @discardableResult func prepare(for state: SelectionState) -> Bool
  /// Draws the lifted items of this kind with the state's transform on the page whose uniforms are `geometry` (the caller checked that
  /// this is the page the selection is on now). Returns the instances drawn.
  @discardableResult func encode(state: SelectionState, geometry: PageUniforms, into encoder: MTLRenderCommandEncoder) -> Int
  /// What the layer holds now, for the HUD: instances, buffers built, milliseconds of the last build, GPU bytes.
  var instanceCount: Int { get }
  var builds: Int { get }
  var buildMs: Double { get }
  var gpuBytes: Int { get }
}

/// The resources of one kind of content that take part in the lasso's lift: they know the selection (to hide what it lifted from their
/// pages), whether a picture of a page may show it, and the layer that draws it while lifted.
public protocol SelectionParticipant: PageContentResources {
  var selection: SelectionState? { get set }
  /// Off while a picture of a page is made (a screenshot shows the page as it is, not a selection lifted in the middle of a drag).
  var drawsSelection: Bool { get set }
  var liftedLayer: LiftedLayer { get }
}

extension PageUniforms {
  /// Sets the transform every lifted instance of this page's draw gets: the state's carried base, then the drag's transform, then the shift
  /// from the page the items came from to the one they are drawn on. The one transform uniform, for every kind of item.
  mutating func applyLift(of state: SelectionState) {
    let t = state.layerBase.then(state.transform), o = state.targetOffset
    transform = SIMD4<Float>(Float(t.a), Float(t.b), Float(t.tx + o.x), Float(t.ty + o.y))
  }
}

/// Fans the content protocol out to several kinds of content (the images and the ink): a frame's bracket, the preparation of the pages
/// about to come into view, compaction, and the sum of the statistics.
public final class CompositePageContent: PageContentResources {
  public private(set) var parts: [PageContentResources]

  public init(_ parts: [PageContentResources]) { self.parts = parts }

  public func beginFrame() { parts.forEach { $0.beginFrame() } }
  public func endFrame() { parts.forEach { $0.endFrame() } }

  @discardableResult
  public func prepare(_ ids: [PageID]) -> Bool {
    // One page per call, whichever kind has work first (images before ink: a placeholder never shows over finished ink).
    for part in parts where part.prepare(ids) { return true }
    return false
  }

  @discardableResult
  public func compactOnePage() -> Bool {
    for part in parts where part.compactOnePage() { return true }
    return false
  }

  public var statistics: ContentStatistics {
    var total = ContentStatistics()
    for part in parts { total.add(part.statistics) }
    return total
  }
}
