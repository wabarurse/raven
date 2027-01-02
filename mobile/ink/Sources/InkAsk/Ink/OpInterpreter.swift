import Foundation
import simd
import InkCore

/// The pen the answer draws with when an op names none: the colour of its ink and how thick it is.
public struct InkStyle: Equatable {
  /// 0xRRGGBB. The draft's own colour (not the owner's pen colour), so the owner can tell the answer from his ink: a blue, deep enough for light paper.
  public var colorHex: UInt32
  /// The same on dark paper (a light blue: the deep one is hard to see there).
  public var darkColorHex: UInt32
  /// The line width, page units.
  public var penWidth: Double
  /// The colour of a highlight that names none.
  public var highlightHex: UInt32

  public init(colorHex: UInt32 = 0x1F5FD0, darkColorHex: UInt32 = 0x6CB4FF, penWidth: Double = 2, highlightHex: UInt32 = 0xFFD60A) {
    self.colorHex = colorHex
    self.darkColorHex = darkColorHex
    self.penWidth = penWidth
    self.highlightHex = highlightHex
  }
}

/// Turns one op into paths on the card: validates every number, draws the shape, moves a frame that is only slightly off the card back onto it,
/// and clips the rest to the card. Pure: the same op gives the same paths.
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
  /// Text keeps this far from the card's right edge (and, centred, from its left): it wraps earlier rather than touch the border.
  static let textMargin = 16.0

  var style: InkStyle
  var layout = TextLayout()

  init(style: InkStyle = InkStyle()) { self.style = style }

  /// Nil when nothing can be drawn: a field missing or out of range, a kind of op this client does not know, nothing of it on the page.
  ///
  /// `darkPaper`: the page the op is drawn on is dark. An op's own colour is moved into a lightness range that can be read on that paper (a dark blue the
  /// model picked for light paper would vanish on a dark one); a highlight's colour is a marker and is left as it is.
  func interpret(_ op: AskOp, pageSize: Vec2, darkPaper: Bool = false) -> InkOutput? {
    let width = min(max(finite(op.width) ?? style.penWidth, OpInterpreter.minimumWidth), OpInterpreter.maximumWidth)
    let radius = width / 2
    let color = InkColor(hex: op.colorHex.map { Legibility.adjust($0, darkPaper: darkPaper) } ?? (darkPaper ? style.darkColorHex : style.colorHex))
    var output: InkOutput
    var isFrame = false
    switch op.shape {
    case .unreadable, .undo: return nil
    case .stroke(let points):
      guard (1...OpInterpreter.maximumPoints).contains(points.count), points.allSatisfy({ ok($0.x, $0.y) }) else { return nil }
      let nodes = points.map { PathPoint($0.x, $0.y, r: radius * pressureFactor($0.pressure)) }
      // Smoothed, but a corner stays a corner (a box drawn as one stroke has four alike, not two round ones): the stroke is cut at each sharp turn, every run smooth.
      output = InkOutput(paths: OpInterpreter.runs(between: nodes).map { InkPath($0, smooth: $0.count > 2) }, color: color)
    case .line(let a, let b):
      guard ok(a), ok(b) else { return nil }
      let pts = a == b ? [PathPoint(a, r: radius)] : [PathPoint(a, r: radius), PathPoint(b, r: radius)]
      output = InkOutput(paths: [InkPath(pts)], color: color)
    case .arrow(let a, let b):
      guard ok(a), ok(b), (b - a).length >= 1 else { return nil }
      output = InkOutput(paths: arrow(from: a, to: b, radius: radius), color: color)
    case .rect(let frame, let label):
      guard let f = normalised(frame), f.width >= 0.5 || f.height >= 0.5, okLabel(label) else { return nil }
      let corners = [Vec2(f.minX, f.minY), Vec2(f.maxX, f.minY), Vec2(f.maxX, f.maxY), Vec2(f.minX, f.maxY), Vec2(f.minX, f.minY)]
      output = InkOutput(paths: [InkPath(corners.map { PathPoint($0, r: radius) })] + labelPaths(label, in: f, inner: 1, radius: radius), color: color)
      isFrame = true
    case .diamond(let frame, let label):
      guard let f = normalised(frame), f.width >= 0.5, f.height >= 0.5, okLabel(label) else { return nil }
      let corners = [Vec2(f.mid.x, f.minY), Vec2(f.maxX, f.mid.y), Vec2(f.mid.x, f.maxY), Vec2(f.minX, f.mid.y), Vec2(f.mid.x, f.minY)]
      output = InkOutput(paths: [InkPath(corners.map { PathPoint($0, r: radius) })] + labelPaths(label, in: f, inner: 0.5, radius: radius), color: color)
      isFrame = true
    case .ellipse(let frame, let label):
      guard let f = normalised(frame), f.width >= 0.5, f.height >= 0.5, okLabel(label) else { return nil }
      output = InkOutput(paths: [InkPath(ellipse(f).map { PathPoint($0, r: radius) })] + labelPaths(label, in: f, inner: 0.5.squareRoot(), radius: radius), color: color)
      isFrame = true
    case .curve(let points):
      guard (2...OpInterpreter.maximumPoints).contains(points.count), points.allSatisfy(ok) else { return nil }
      let dense = CurveSampler.catmullRom(points).map { PathPoint($0, r: radius) }
      output = InkOutput(paths: [InkPath(dense, smooth: true)], color: color)
    case .text(let spec):
      guard ok(spec.x, spec.y), spec.size.isFinite, spec.size > 0, !spec.text.isEmpty, okLength(spec.text) else { return nil }
      if let m = spec.maxWidth, !m.isFinite { return nil }
      let size = min(max(spec.size, OpInterpreter.minimumTextSize), OpInterpreter.maximumTextSize)
      let margin = OpInterpreter.textMargin
      let room = spec.align == .center ? 2 * min(spec.x - margin, pageSize.x - margin - spec.x) : pageSize.x - margin - spec.x
      let wrapAt = min(max(min(spec.maxWidth ?? room, room), size), OpInterpreter.maximumCoordinate)
      let lines = layout.polylines(text: spec.text, x: spec.x, y: spec.y, size: size, maxWidth: wrapAt, align: spec.align)
      guard !lines.isEmpty else { return nil }
      let textRadius = textRadius(size: size, explicit: finite(op.width) != nil, radius: radius)
      output = InkOutput(paths: lines.map { InkPath($0.map { PathPoint($0, r: textRadius) }) }, color: color)
      isFrame = true
    case .graph(let spec):
      guard let plotted = graph(spec, radius: radius, color: color) else { return nil }
      output = plotted
      isFrame = true
    case .highlight(let frame):
      guard let f = normalised(frame), f.width >= 1, f.height >= 1 else { return nil }
      // Cut to the page before it is filled with bars: a bar is as thick as the frame is long, and the clip below only sees its centre line.
      guard let visible = OpInterpreter.visiblePart(of: f, on: pageSize) else { return nil }
      let hex = op.colorHex ?? style.highlightHex
      output = InkOutput(paths: [highlightBand(visible)], color: InkColor(RGBA(hex: hex, alpha: OpInterpreter.highlightAlpha)))
    }
    let page = Rect(origin: .zero, size: pageSize)
    if isFrame { output = moved(onto: page, output) }
    output.paths = output.paths.flatMap { PathClipper.clip($0, to: page) }
    return output.paths.isEmpty ? nil : output
  }

  /// The points cut into runs at every sharp turn (more than `cornerAngle` between two segments that are both longer than a few units): each run ends
  /// on the corner point and the next starts on it, so the drawing stays one line and the corner is as sharp at every turn.
  static let cornerAngle = 40.0 * Double.pi / 180
  static func runs(between points: [PathPoint]) -> [[PathPoint]] {
    guard points.count > 2 else { return [points] }
    var runs: [[PathPoint]] = []
    var current = [points[0]]
    for i in 1..<(points.count - 1) {
      current.append(points[i])
      let a = points[i].p - points[i - 1].p, b = points[i + 1].p - points[i].p
      let la = a.length, lb = b.length
      guard la >= 3, lb >= 3 else { continue }
      let cosine = max(min((a.x * b.x + a.y * b.y) / (la * lb), 1), -1)
      if acos(cosine) > cornerAngle {
        runs.append(current)
        current = [points[i]]
      }
    }
    current.append(points[points.count - 1])
    runs.append(current)
    return runs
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
    // Without a size the text fills its shape (about half the shape's free height, 20 to 36); a size is the most it may be.
    let wanted = min(max(label.size ?? min(max(frame.height * inner * 0.5, 20), 36), OpInterpreter.minimumTextSize), OpInterpreter.maximumTextSize)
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

  /// A highlight as ONE capsule: a single segment as thick as the frame is thin, its round ends inside the frame. One instance is drawn once, so the marker is a single even band at
  /// one alpha whatever the GPU (no bars that overlap and add up where a renderer cannot union them), with clean ends.
  private func highlightBand(_ f: Rect) -> InkPath {
    let horizontal = f.width >= f.height
    let thin = horizontal ? f.height : f.width, long = horizontal ? f.width : f.height
    let r = thin / 2
    let centre = horizontal ? Vec2(f.minX + long / 2, f.minY + r) : Vec2(f.minX + r, f.minY + long / 2)
    guard long > thin + 0.5 else { return InkPath([PathPoint(centre, r: min(r, long / 2))]) }
    let from = horizontal ? Vec2(f.minX + r, centre.y) : Vec2(centre.x, f.minY + r)
    let to = horizontal ? Vec2(f.maxX - r, centre.y) : Vec2(centre.x, f.maxY - r)
    return InkPath([PathPoint(from, r: r), PathPoint(to, r: r)], single: true)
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


/// Moves a colour until it can be read on a paper: light ink on dark paper, deep ink on light paper (a contrast of about 3 : 1 at least). Hue and saturation stay;
/// a colour that already reads is left exactly as it is.
enum Legibility {
  /// The brightest (relative luminance) ink that reads on light paper, and the darkest that reads on dark paper.
  static let brightestOnLight = 0.30
  static let darkestOnDark = 0.20

  static func adjust(_ hex: UInt32, darkPaper: Bool) -> UInt32 {
    func reads(_ hex: UInt32) -> Bool { darkPaper ? luminance(hex) >= darkestOnDark : luminance(hex) <= brightestOnLight }
    guard !reads(hex) else { return hex }
    let (h, s, l) = hsl(hex)
    var lightness = l
    var out = hex
    for _ in 0..<60 {
      lightness = min(max(lightness + (darkPaper ? 0.02 : -0.02), 0), 1)
      out = rgb(h, s, lightness)
      if reads(out) { break }
    }
    return out
  }

  static func luminance(_ hex: UInt32) -> Double {
    func channel(_ shift: UInt32) -> Double {
      let v = Double((hex >> shift) & 255) / 255
      return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
  }

  private static func hsl(_ hex: UInt32) -> (Double, Double, Double) {
    let r = Double((hex >> 16) & 255) / 255, g = Double((hex >> 8) & 255) / 255, b = Double(hex & 255) / 255
    let hi = max(r, g, b), lo = min(r, g, b)
    let l = (hi + lo) / 2, d = hi - lo
    guard d > 0 else { return (0, 0, l) }
    let s = d / (1 - abs(2 * l - 1))
    var h: Double
    if hi == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) } else if hi == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
    h /= 6
    if h < 0 { h += 1 }
    return (h, s, l)
  }

  private static func rgb(_ h: Double, _ s: Double, _ l: Double) -> UInt32 {
    let c = (1 - abs(2 * l - 1)) * s
    let x = c * (1 - abs((h * 6).truncatingRemainder(dividingBy: 2) - 1))
    let m = l - c / 2
    let (r, g, b): (Double, Double, Double)
    switch Int(h * 6) % 6 {
    case 0: (r, g, b) = (c, x, 0)
    case 1: (r, g, b) = (x, c, 0)
    case 2: (r, g, b) = (0, c, x)
    case 3: (r, g, b) = (0, x, c)
    case 4: (r, g, b) = (x, 0, c)
    default: (r, g, b) = (c, 0, x)
    }
    func byte(_ v: Double) -> UInt32 { UInt32(min(max((v + m) * 255, 0), 255).rounded()) }
    return byte(r) << 16 | byte(g) << 8 | byte(b)
  }
}
