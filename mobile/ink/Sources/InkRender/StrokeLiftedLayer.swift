import Foundation
import Metal
import InkCore

/// The stroke kind's lifted layer: the lifted selection's own instance buffer: the instances of its strokes in z-order (the same 44-byte records, the same union tokens
/// as in the page's buffer), built once per selection, drawn through the stroke shader with a transform uniform. While a selection is
/// dragged or resized the only thing that changes from frame to frame is that uniform, so a frame costs one draw call and four floats
/// however many strokes move (50 000 segments for 5 000 strokes), and nothing is committed to the store until the drop.
///
/// The buffer holds the strokes as they were when the selection was made; `SelectionState.layerBase` is how far they have been moved since
/// (by drops), so a drop does not rebuild it.
///
/// A rebuild is a NEW MTLBuffer (the one a frame in flight reads is never written). The instances are built when a selection is made
/// (the first frame that shows it), not when it lifts, so lifting is a hide-from-the-page plus a draw call, never a build.
final class StrokeLiftedLayer: LiftedLayer {
  let kind = PageItemKind.strokes
  private let device: MTLDevice
  private let pipeline: MTLRenderPipelineState
  private(set) var instances: MTLBuffer?
  private(set) var instanceCount = 0
  private var builtRevision = -1
  /// Whether `prepare` would build (a different set of strokes than the buffer holds).
  func needsBuild(for state: SelectionState) -> Bool { state.layerRevision != builtRevision }
  /// Milliseconds the last build took.
  private(set) var buildMs = 0.0
  private(set) var builds = 0

  init(device: MTLDevice, pipeline: MTLRenderPipelineState) {
    self.device = device
    self.pipeline = pipeline
  }

  var gpuBytes: Int { instances?.length ?? 0 }

  /// Brings the buffer up to date with the selection (a no-op while it is the same selection).
  @discardableResult
  func prepare(for state: SelectionState) -> Bool {
    guard state.layerRevision != builtRevision else { return false }
    builtRevision = state.layerRevision
    instances = nil
    instanceCount = 0
    guard let selection = state.selection else { return false }
    let started = ProcessInfo.processInfo.systemUptime
    let total = selection.segmentCount
    guard total > 0, let buffer = device.makeBuffer(length: total * StrokeInstances.stride, options: .storageModeShared) else { return false }
    buffer.label = "selection layer"
    let base = buffer.contents().bindMemory(to: SegmentInstance.self, capacity: total)
    var n = 0
    for set in selection.strokeSets { for stroke in set.strokes { n += StrokeInstances.write(stroke, to: base + n) } }
    instances = buffer
    instanceCount = n
    buildMs = (ProcessInfo.processInfo.systemUptime - started) * 1000
    builds += 1
    return true
  }

  /// Draws the lifted selection with the state's transform on the page whose uniforms are `geometry` (the page under the selection's
  /// middle: `state.targetPage`). Returns the instances drawn.
  @discardableResult
  func encode(state: SelectionState, geometry: PageUniforms, into encoder: MTLRenderCommandEncoder) -> Int {
    guard state.isLifted, let instances, instanceCount > 0 else { return 0 }
    var u = geometry
    u.applyLift(of: state)
    encoder.setRenderPipelineState(pipeline)
    encoder.setVertexBytes(&u, length: MemoryLayout<PageUniforms>.stride, index: 0)
    encoder.setFragmentBytes(&u, length: MemoryLayout<PageUniforms>.stride, index: 0)
    encoder.setVertexBuffer(instances, offset: 0, index: 1)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instanceCount)
    return instanceCount
  }
}
