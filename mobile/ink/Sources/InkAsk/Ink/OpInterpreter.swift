import Foundation
import simd
import InkCore

/// The pen the answer draws with when an op names none: the colour of its ink and how thick it is.
public struct InkStyle: Equatable {
  /// 0xRRGGBB. The draft's own colour (not the owner's pen colour), so the owner can tell the answer from his ink.
  public var colorHex: UInt32
  /// The line width, page units.
  public var penWidth: Double
  /// The colour of a highlight that names none.
  public var highlightHex: UInt32

  public init(colorHex: UInt32 = 0x1F6FEB, penWidth: Double = 2, highlightHex: UInt32 = 0xFFD60A) {
    self.colorHex = colorHex
    self.penWidth = penWidth
    self.highlightHex = highlightHex
  }
}

/// Turns one op into paths on a page: validates every number, draws the shape, moves a frame that is only slightly off the page back onto it,
/// and clips the rest to the page. Pure: the same op gives the same paths.
struct OpInterpreter {
  static let maximumCoordinate = 1e6
  static let minimumWidth = 0.3
  static let maximumWidth = 40.0
  static let minimumTextSize = 6.0
  static let maximumTextSize = 150.0
  static let maximumPoints = 400
  static let maximumTextLength = 1000
  static let maximumFunctions = 4
  static let maximumRange = 1e12
  /// A frame (rect, ellipse, text, graph, highlight) that overhangs the page by no more than this is moved onto it.
  static let nudge = 40.0
  static let highlightAlpha = 0.35

  var style: InkStyle
  var layout = TextLayout()

  init(style: InkStyle = InkStyle()) { self.style = style }

  func interpret(_ op: AskOp, pageSize: Vec2) -> Result<InkOutput, DrawFailure> {
    let width = min(max(finite(op.width) ?? style.penWidth, OpInterpreter.minimumWidth), OpInterpreter.maximumWidth)
    let radius = width / 2
    let color = InkColor(hex: op.colorHex ?? style.colorHex)
    var output: InkOutput
    var isFrame = false
    switch op.shape {
    case .unsupported: return .failure(.unsupported)
    case .malformed, .undo: return .failure(.invalid)
    case .stroke(let points):
      guard (1...OpInterpreter.maximumPoints).contains(points.count), points.allSatisfy({ ok($0.x, $0.y) }) else { return .failure(.invalid) }
      let nodes = points.map { PathPoint($0.x, $0.y, r: radius * pressureFactor($0.pressure)) }
      output = InkOutput(paths: [InkPath(nodes, smooth: nodes.count > 2)], color: color)
    case .line(let a, let b):
      guard ok(a), ok(b) else { return .failure(.invalid) }
      let pts = a == b ? [PathPoint(a, r: radius)] : [PathPoint(a, r: radius), PathPoint(b, r: radius)]
      output = InkOutput(paths: [InkPath(pts)], color: color)
    case .arrow(let a, let b):
      guard ok(a), ok(b), (b - a).length >= 1 else { return .failure(.invalid) }
      output = InkOutput(paths: arrow(from: a, to: b, radius: radius), color: color)
    case .rect(let frame, let label):
      guard let f = normalised(frame), f.width >= 0.5 || f.height >= 0.5, okLabel(label) else { return .failure(.invalid) }
      let corners = [Vec2(f.minX, f.minY), Vec2(f.maxX, f.minY), Vec2(f.maxX, f.maxY), Vec2(f.minX, f.maxY), Vec2(f.minX, f.minY)]
      output = InkOutput(paths: [InkPath(corners.map { PathPoint($0, r: radius) })] + labelPaths(label, in: f, inner: 1, radius: radius), color: color)
      isFrame = true
    case .diamond(let frame, let label):
      guard let f = normalised(frame), f.width >= 0.5, f.height >= 0.5, okLabel(label) else { return .failure(.invalid) }
      let corners = [Vec2(f.mid.x, f.minY), Vec2(f.maxX, f.mid.y), Vec2(f.mid.x, f.maxY), Vec2(f.minX, f.mid.y), Vec2(f.mid.x, f.minY)]
      output = InkOutput(paths: [InkPath(corners.map { PathPoint($0, r: radius) })] + labelPaths(label, in: f, inner: 0.5, radius: radius), color: color)
      isFrame = true
    case .ellipse(let frame, let label):
      guard let f = normalised(frame), f.width >= 0.5, f.height >= 0.5, okLabel(label) else { return .failure(.invalid) }
      output = InkOutput(paths: [InkPath(ellipse(f).map { PathPoint($0, r: radius) })] + labelPaths(label, in: f, inner: 0.5.squareRoot(), radius: radius), color: color)
      isFrame = true
    case .curve(let points):
      guard (2...OpInterpreter.maximumPoints).contains(points.count), points.allSatisfy(ok) else { return .failure(.invalid) }
      let dense = CurveSampler.catmullRom(points).map { PathPoint($0, r: radius) }
      output = InkOutput(paths: [InkPath(dense, smooth: true)], color: color)
    case .text(let spec):
      guard ok(spec.x, spec.y), spec.size.isFinite, spec.size > 0, !spec.text.isEmpty, okLength(spec.text) else { return .failure(.invalid) }
      if let m = spec.maxWidth, !m.isFinite { return .failure(.invalid) }
      let size = min(max(spec.size, OpInterpreter.minimumTextSize), OpInterpreter.maximumTextSize)
      let room = spec.align == .center ? 2 * min(spec.x, pageSize.x - spec.x) - 16 : pageSize.x - spec.x - 8
      let wrapAt = min(max(spec.maxWidth ?? room, size), OpInterpreter.maximumCoordinate)
      let lines = layout.polylines(text: spec.text, x: spec.x, y: spec.y, size: size, maxWidth: wrapAt, align: spec.align)
      guard !lines.isEmpty else { return .failure(.invalid) }
      let textRadius = textRadius(size: size, explicit: finite(op.width) != nil, radius: radius)
      output = InkOutput(paths: lines.map { InkPath($0.map { PathPoint($0, r: textRadius) }) }, color: color)
      isFrame = true
    case .graph(let spec):
      guard let plotted = graph(spec, radius: radius, color: color) else { return .failure(.invalid) }
      output = plotted
      isFrame = true
    case .highlight(let frame):
      guard let f = normalised(frame), f.width >= 1, f.height >= 1 else { return .failure(.invalid) }
      // Cut to the page before it is filled with bars: a bar is as thick as the frame is long, and the clip below only sees its centre line.
      guard let visible = OpInterpreter.visiblePart(of: f, on: pageSize) else { return .failure(.outside) }
      let hex = op.colorHex ?? style.highlightHex
      output = InkOutput(paths: highlightBars(visible), color: InkColor(RGBA(hex: hex, alpha: OpInterpreter.highlightAlpha)), unionized: true)
    }
    let page = Rect(origin: .zero, size: pageSize)
    if isFrame { output = moved(onto: page, output) }
    output.paths = output.paths.flatMap { PathClipper.clip($0, to: page) }
    return output.paths.isEmpty ? .failure(.outside) : .success(output)
  }

  // MARK: Text

  private func textRadius(size: Double, explicit: Bool, radius: Double) -> Double {
    explicit ? radius : min(radius, max(size / 22, 0.4))
  }

  private func okLabel(_ label: BoxLabel?) -> Bool {
    guard let label else { return true }
    if let size = label.size, !size.isFinite { return false }
    return okLength(label.text)
  }

  /// Counted in code points: one visible character can carry thousands of accents.
  private func okLength(_ text: String) -> Bool { text.unicodeScalars.count <= OpInterpreter.maximumTextLength }

  /// The label of a shape: centred in the part of the frame the shape leaves free (`inner`: how much of the frame's width and height that is),
  /// kept from touching the line, shrunk (down to the smallest readable size) or wrapped to fit. A shape too small to hold text is drawn without it.
  private func labelPaths(_ label: BoxLabel?, in frame: Rect, inner: Double, radius: Double) -> [InkPath] {
    guard let label else { return [] }
    let pad = max(4, 0.06 * min(frame.width, frame.height)) + radius
    let room = Vec2(frame.width * inner - 2 * pad, frame.height * inner - 2 * pad)
    guard room.x >= 12, room.y >= OpInterpreter.minimumTextSize else { return [] }
    let wanted = min(max(label.size ?? 20, OpInterpreter.minimumTextSize), OpInterpreter.maximumTextSize)
    let fit = layout.polylines(text: label.text, centeredIn: room, at: frame.mid, size: wanted, minimum: OpInterpreter.minimumTextSize)
    let r = textRadius(size: fit.size, explicit: false, radius: radius)
    return fit.lines.map { InkPath($0.map { PathPoint($0, r: r) }) }
  }

  // MARK: Checks

  private func finite(_ v: Double?) -> Double? {
    guard let v, v.isFinite, abs(v) <= OpInterpreter.maximumCoordinate else { return nil }
    return v
  }

  private func ok(_ values: Double...) -> Bool { values.allSatisfy { $0.isFinite && abs($0) <= OpInterpreter.maximumCoordinate } }
  private func ok(_ p: Vec2) -> Bool { ok(p.x, p.y) }

  /// A range that can be plotted: not so large or so narrow that a Double cannot tell its points apart (the ticks would overflow an Int).
  private func okRange(_ r: ClosedRange<Double>) -> Bool {
    let largest = max(abs(r.lowerBound), abs(r.upperBound))
    return largest <= OpInterpreter.maximumRange && r.upperBound - r.lowerBound >= max(largest * 1e-9, 1e-12)
  }

  private func normalised(_ r: Rect) -> Rect? {
    guard ok(r.minX, r.minY, r.width, r.height), ok(r.maxX, r.maxY) else { return nil }
    return Rect(x: min(r.minX, r.maxX), y: min(r.minY, r.maxY), width: abs(r.width), height: abs(r.height))
  }

  private func pressureFactor(_ pressure: Double?) -> Double {
    guard let p = pressure, p.isFinite else { return 1 }
    return 0.3 + 1.4 * min(max(p, 0), 1)
  }

  // MARK: Shapes

  private func arrow(from a: Vec2, to b: Vec2, radius: Double) -> [InkPath] {
    let length = (b - a).length
    let direction = (b - a) / length
    let head = min(max(radius * 8 + 6, length * 0.18), 26, length * 0.6)
    func wing(_ angle: Double) -> Vec2 {
      let c = cos(angle), s = sin(angle)
      let back = -direction
      return b + Vec2(back.x * c - back.y * s, back.x * s + back.y * c) * head
    }
    let spread = Double.pi / 6.5
    return [
      InkPath([PathPoint(a, r: radius), PathPoint(b, r: radius)]),
      InkPath([PathPoint(wing(spread), r: radius), PathPoint(b, r: radius), PathPoint(wing(-spread), r: radius)]),
    ]
  }

  private func ellipse(_ f: Rect) -> [Vec2] {
    let a = f.width / 2, b = f.height / 2
    let perimeter = Double.pi * (3 * (a + b) - ((3 * a + b) * (a + 3 * b)).squareRoot())
    let count = min(max(Int((perimeter / 4).rounded(.up)), 32), 240)
    return (0...count).map { i in
      let t = -Double.pi / 2 + 2 * Double.pi * Double(i) / Double(count)
      return Vec2(f.mid.x + a * cos(t), f.mid.y + b * sin(t))
    }
  }

  /// A highlight as bars of ink laid side by side along the long side, overlapping by three quarters (so the ends look straight), drawn as one shape: a rounded rectangle of even colour.
  private func highlightBars(_ f: Rect) -> [InkPath] {
    let horizontal = f.width >= f.height
    let thin = horizontal ? f.height : f.width, long = horizontal ? f.width : f.height
    let r = min(thin / 2, max(8, long / 30))
    let count = max(Int(((thin - 2 * r) / (r / 2)).rounded(.up)), 0) + 1
    return (0..<count).map { i in
      let across = count == 1 ? thin / 2 : r + (thin - 2 * r) * Double(i) / Double(count - 1)
      let from = horizontal ? Vec2(f.minX + r, f.minY + across) : Vec2(f.minX + across, f.minY + r)
      let to = horizontal ? Vec2(f.maxX - r, f.minY + across) : Vec2(f.minX + across, f.maxY - r)
      return InkPath(from == to || long <= 2 * r ? [PathPoint(from, r: r)] : [PathPoint(from, r: r), PathPoint(to, r: r)])
    }
  }

  private func graph(_ spec: GraphSpec, radius: Double, color: InkColor) -> InkOutput? {
    guard let frame = normalised(spec.frame), frame.width >= 20, frame.height >= 20,
          okRange(spec.xRange), okRange(spec.yRange),
          (1...OpInterpreter.maximumFunctions).contains(spec.functions.count) else { return nil }
    var expressions: [MathExpression] = []
    for text in spec.functions {
      guard let e = try? MathExpression(text) else { return nil }
      expressions.append(e)
    }
    var framed = spec
    framed.frame = frame
    let geometry = GraphPlotter.plot(framed, expressions: expressions)
    let axisRadius = max(radius * 0.6, 0.25)
    let paths = geometry.axes.map { InkPath($0.map { PathPoint($0, r: axisRadius) }) }
      + geometry.curves.map { InkPath($0.map { PathPoint($0, r: radius) }) }
    return InkOutput(paths: paths, color: color)
  }

  /// How far to slide a frame that hangs over the page edge by at most `nudge`, so that it is inside; a bigger overhang is left for the clip.
  private static func slide(_ box: Rect, onto page: Vec2) -> Vec2 {
    guard box.width <= page.x, box.height <= page.y, box.minX >= -nudge, box.minY >= -nudge, box.maxX <= page.x + nudge, box.maxY <= page.y + nudge else { return .zero }
    return Vec2(box.minX < 0 ? -box.minX : min(page.x - box.maxX, 0), box.minY < 0 ? -box.minY : min(page.y - box.maxY, 0))
  }

  private static func visiblePart(of frame: Rect, on page: Vec2) -> Rect? {
    let origin = frame.origin + slide(frame, onto: page)
    let lo = simd_max(origin, .zero), hi = simd_min(origin + frame.size, page)
    return hi.x - lo.x >= 1 && hi.y - lo.y >= 1 ? Rect(origin: lo, size: hi - lo) : nil
  }

  private func moved(onto page: Rect, _ output: InkOutput) -> InkOutput {
    let points = output.paths.lazy.flatMap(\.points).map(\.p)
    guard let first = points.first else { return output }
    let lo = points.reduce(first) { simd_min($0, $1) }, hi = points.reduce(first) { simd_max($0, $1) }
    let shift = OpInterpreter.slide(Rect(origin: lo, size: hi - lo), onto: page.size)
    guard shift != .zero else { return output }
    var moved = output
    moved.paths = output.paths.map { path in
      InkPath(path.points.map { PathPoint($0.p + shift, r: $0.r) }, smooth: path.smooth)
    }
    return moved
  }
}
