import Foundation
import Metal
import simd
import InkCore

/// Mirrors `OverlayUniforms` in the overlay shader: 16 bytes.
struct OverlayUniforms {
  var viewport = SIMD2<Float>(0, 0)
  var pixelsPerPoint: Float = 1
  var pad: Float = 0
}

/// Mirrors `OverlayPrimitive` in the overlay shader field for field: 80 bytes.
struct OverlayPrimitive {
  var p0 = SIMD2<Float>(0, 0)
  var p1 = SIMD2<Float>(0, 0)
  var color = SIMD4<Float>(0, 0, 0, 0)
  var outline = SIMD4<Float>(0, 0, 0, 0)
  var width: Float = 1
  var radius: Float = 0
  var dashOn: Float = 0
  var dashOff: Float = 0
  var s0: Float = 0
  var kind: UInt32 = 0
  var pad0: Float = 0
  var pad1: Float = 0
}

/// Draws the lasso's marks over the pages, in the same pass, through the same camera: the loop being drawn (dashed, closed by a straight
/// line), the selected area's outline and the handles on its bounds. Positions are computed from page data and the frame's camera, so they are one with the page in every
/// pan and zoom; sizes (line widths, handle discs, dashes) are in view points, so they are the same on the glass at every zoom.
public final class OverlayRenderer {
  private let pipeline: MTLRenderPipelineState
  private let device: MTLDevice
  private var ring: [MTLBuffer?] = Array(repeating: nil, count: IndexRing.slots)
  private var next = 0
  /// Primitives drawn in the last frame (tests, the HUD).
  public private(set) var primitivesDrawn = 0

  static let accent = SIMD4<Float>(0.40, 0.62, 1.0, 1)
  static let halo = SIMD4<Float>(0, 0, 0, 0.38)

  public init(context: MetalContext) throws {
    device = context.device
    pipeline = try context.pipeline(vertex: "overlayVertex", fragment: "overlayFragment")
  }

  /// Everything the lasso shows for this frame, as primitives (the same list a test reads).
  static func primitives(cursor: ToolCursor?, selection: SelectionState?, layout: NotebookLayout, camera: Camera) -> [OverlayPrimitive] {
    var out: [OverlayPrimitive] = []
    func premultiplied(_ c: SIMD4<Float>, _ alpha: Float = 1) -> SIMD4<Float> { SIMD4<Float>(c.x * c.w * alpha, c.y * c.w * alpha, c.z * c.w * alpha, c.w * alpha) }
    func f2(_ v: Vec2) -> SIMD2<Float> { SIMD2<Float>(Float(v.x), Float(v.y)) }

    func line(_ a: Vec2, _ b: Vec2, width: Double, color: SIMD4<Float>, dash: (on: Double, off: Double)? = nil, s0: Double = 0) {
      var p = OverlayPrimitive()
      p.p0 = f2(a); p.p1 = f2(b)
      p.color = premultiplied(color)
      p.width = Float(width)
      p.dashOn = Float(dash?.on ?? 0); p.dashOff = Float(dash?.off ?? 0)
      p.s0 = Float(s0)
      out.append(p)
    }
    func disc(_ c: Vec2, radius: Double, fill: SIMD4<Float>, outline: SIMD4<Float>, width: Double) {
      var p = OverlayPrimitive()
      p.p0 = f2(c)
      p.color = premultiplied(fill)
      p.outline = premultiplied(outline)
      p.width = Float(width)
      p.radius = Float(radius)
      p.kind = 1
      out.append(p)
    }

    // A closed shape: dashed, a dark halo under a light line, the last point joined to the first (a loop's own closing line is the straight
    // one the selection will use). The same look while the loop is drawn and, after the lift, on the selected area's outline.
    func closedDashed(_ view: [Vec2]) {
      let dash = (on: min(max(6 * camera.zoom, 5), 12), off: min(max(4 * camera.zoom, 4), 8))
      var s = 0.0
      for i in 0..<view.count {
        let a = view[i], b = view[(i + 1) % view.count]
        if i + 1 == view.count && view.count < 3 { break }
        line(a, b, width: 3.6, color: halo)
        line(a, b, width: 1.7, color: SIMD4<Float>(1, 1, 1, 0.95), dash: dash, s0: s)
        s += simd_distance(a, b)
      }
    }

    if let loop = cursor?.loop?.points, loop.count >= 2 {
      closedDashed(loop.map { camera.viewPoint(fromNotebook: $0) })
    }

    // The selected area: its outline (it moves, turns and scales with the selection) and small quiet handles on the corners of its bounds.
    // The ink itself is drawn as it is: no tint, no box.
    if let crop = selection?.cropSession, let frame = layout.frames.first(where: { $0.id == crop.page }) {
      // Cropping: the window's frame with a handle on each corner and each edge middle (the picture is drawn dimmed around it).
      let geometry = CropGeometry(session: crop, pageOrigin: frame.rect.origin)
      closedDashed(geometry.viewCorners(camera))
      for (i, c) in geometry.viewHandles(camera).enumerated() { disc(c, radius: i < 4 ? 6 : 5, fill: SIMD4<Float>(1, 1, 1, 0.95), outline: accent, width: 1.5) }
    } else if let state = selection, let selected = state.selection, let frame = layout.frames.first(where: { $0.id == selected.page }) {
      let geometry = SelectionGeometry(selection: selected, transform: state.isLifted ? state.transform : .identity, pageOrigin: frame.rect.origin)
      closedDashed(geometry.viewOutline(camera))
      for c in geometry.viewCorners(camera) { disc(c, radius: 4, fill: SIMD4<Float>(1, 1, 1, 0.9), outline: accent, width: 1.5) }
    }
    return out
  }

  func encode(cursor: ToolCursor?, selection: SelectionState?, layout: NotebookLayout, camera: Camera, pixelsPerPoint: Float, into encoder: MTLRenderCommandEncoder) {
    let list = Self.primitives(cursor: cursor, selection: selection, layout: layout, camera: camera)
    primitivesDrawn = list.count
    guard !list.isEmpty else { return }
    let needed = list.count * MemoryLayout<OverlayPrimitive>.stride
    let slot = next
    next = (next + 1) % IndexRing.slots
    if ring[slot] == nil || ring[slot]!.length < needed {
      ring[slot] = device.makeBuffer(length: max(needed * 2, 8192), options: .storageModeShared)
      ring[slot]?.label = "overlay \(slot)"
    }
    guard let buffer = ring[slot] else { return }
    list.withUnsafeBytes { _ = memcpy(buffer.contents(), $0.baseAddress!, needed) }
    var u = OverlayUniforms()
    u.viewport = SIMD2<Float>(Float(camera.viewport.x), Float(camera.viewport.y))
    u.pixelsPerPoint = pixelsPerPoint
    encoder.setRenderPipelineState(pipeline)
    encoder.setVertexBytes(&u, length: MemoryLayout<OverlayUniforms>.stride, index: 0)
    encoder.setFragmentBytes(&u, length: MemoryLayout<OverlayUniforms>.stride, index: 0)
    encoder.setVertexBuffer(buffer, offset: 0, index: 1)
    encoder.setFragmentBuffer(buffer, offset: 0, index: 1)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: list.count)
  }
}
