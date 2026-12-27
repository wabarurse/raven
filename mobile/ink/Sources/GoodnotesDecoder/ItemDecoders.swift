import Foundation

/// Why an item could not be turned into a model object.
public struct ItemFailure: Error, Equatable, CustomStringConvertible {
  public let reason: String
  public init(_ reason: String) { self.reason = reason }
  public var description: String { reason }
}

/// Strategy: reads one kind of item. The registry asks each decoder in turn whether the item is its kind (by class number and tpl format, never by guessing from
/// bytes); an item no decoder claims is reported as unparsed, never skipped silently.
public protocol ItemDecoder {
  /// A name for reports.
  var name: String { get }
  func claims(_ item: RawItem, format: String) -> Bool
  /// The item's content: nothing for an item that is live but empty (a stroke with no path), which counts as nothing; several for an item of more than one piece.
  func decode(_ item: RawItem, image: TplImage) throws -> [GNContent]
}

public struct ItemDecoderRegistry {
  public let decoders: [ItemDecoder]
  public init(_ decoders: [ItemDecoder]) { self.decoders = decoders }

  /// What this build understands: variable-width strokes (both layouts), constant-width path strokes, and the pen's shapes (lines, highlighter paths, rectangles, circles).
  public static let standard = ItemDecoderRegistry([StrokeItemDecoder(), PathStrokeDecoder(), ShapeItemDecoder()])

  public func decoder(for item: RawItem, format: String) -> ItemDecoder? { decoders.first { $0.claims(item, format: format) } }
}

/// `PVariableWidthStroke` (class 1): a centre line, a radius at every node, and the fill outline Goodnotes precomputes (not read).
///
///     vA(v)A(u)A(u)A(v)A(v)A(u)A(u)A(u)A(u)A(v)
///     version(2) | commands | moveTo floats | quad floats | outline: the rest
///
/// Two command sets exist in the owner's files. 0 moveTo (x, y, r) and 1 quadTo (control x, y, r, end x, y, r); and 4, 5, the same with more floats (a moveTo has
/// one more, a quadTo three more after the end node: -0.3, -0.3, 0.6 and the like, pen data this importer does not draw). One moveTo, then quads.
public struct StrokeItemDecoder: ItemDecoder {
  public static let format = "vA(v)A(u)A(u)A(v)A(v)A(u)A(u)A(u)A(u)A(v)"
  public let name = "variable-width stroke"
  public init() {}

  public func claims(_ item: RawItem, format: String) -> Bool { item.kind == 1 && format == Self.format }

  public func decode(_ item: RawItem, image: TplImage) throws -> [GNContent] {
    guard let color = item.color else { throw ItemFailure("stroke without a colour") }
    var r = image.reader()
    let version = try r.u16()
    guard version == 2 else { throw ItemFailure("stroke layout version \(version)") }
    let commands = try r.u16Array()
    let move = try r.floatArray()
    let quads = try r.floatArray()
    if commands.isEmpty { return [] }
    guard let first = commands.first, first == 0 || first == 4 else { throw ItemFailure("stroke does not start with a moveTo (commands \(commands.prefix(4)))") }
    guard commands.dropFirst().allSatisfy({ $0 == 1 || $0 == 5 }) else { throw ItemFailure("stroke has a command other than moveTo, quadTo (or a second moveTo)") }
    let moveWidth = first == 4 ? 4 : 3
    guard move.count == moveWidth else { throw ItemFailure("stroke has \(move.count) moveTo floats") }
    let quadWidths = commands.dropFirst().map { $0 == 5 ? 9 : 6 }
    guard quads.count == quadWidths.reduce(0, +) else { throw ItemFailure("stroke has \(quads.count) quad floats for \(commands.count - 1) quads") }
    guard (move + quads).allSatisfy({ $0.isFinite }) else { throw ItemFailure("stroke holds a non-finite number") }
    let dx = Float(item.offset.x), dy = Float(item.offset.y)
    var segments: [(control: GNNode, end: GNNode)] = []
    var at = 0
    for width in quadWidths {
      segments.append((control: GNNode(x: quads[at] + dx, y: quads[at + 1] + dy, r: quads[at + 2]), end: GNNode(x: quads[at + 3] + dx, y: quads[at + 4] + dy, r: quads[at + 5])))
      at += width
    }
    return [.stroke(GNStroke(color: color, start: GNNode(x: move[0] + dx, y: move[1] + dy, r: move[2]), segments: segments))]
  }
}

/// The other stroke class (4): a header float, then a path of pieces, each a moveTo and quadratic segments.
///
///     vuA(v)A(u)A(u)A(v)A(v)A(u)A(u)A(u)A(u)A(v)
///     version(2) | header float | commands | moveTo floats | quad floats | outline: the rest
///
/// The header is the pen's diameter, or -1 when every node says its own radius. Commands: 0 moveTo (x, y) and 1 quadTo (control x, y, end x, y), both at the header's
/// diameter; 2 moveTo (x, y, r) and 3 quadTo (control x, y, end x, y, control r, end r). One file mixes them within a stroke. Each moveTo starts a piece of its own.
public struct PathStrokeDecoder: ItemDecoder {
  public static let format = "vuA(v)A(u)A(u)A(v)A(v)A(u)A(u)A(u)A(u)A(v)"
  public let name = "path stroke"
  public init() {}

  public func claims(_ item: RawItem, format: String) -> Bool { item.kind == 4 && format == Self.format }

  public func decode(_ item: RawItem, image: TplImage) throws -> [GNContent] {
    guard let color = item.color else { throw ItemFailure("stroke without a colour") }
    var r = image.reader()
    let version = try r.u16()
    guard version == 2 else { throw ItemFailure("stroke layout version \(version)") }
    let diameter = try r.f32()
    let commands = try r.u16Array()
    let move = try r.floatArray()
    let quads = try r.floatArray()
    if commands.isEmpty { return [] }
    guard (move + quads).allSatisfy({ $0.isFinite }), diameter.isFinite else { throw ItemFailure("stroke holds a non-finite number") }
    let constant: Float? = diameter > 0 ? diameter / 2 : nil
    let dx = Float(item.offset.x), dy = Float(item.offset.y)
    var pieces: [GNStroke] = []
    var m = 0, q = 0
    for command in commands {
      switch command {
      case 0, 2:
        let withRadius = command == 2
        guard m + (withRadius ? 3 : 2) <= move.count else { throw ItemFailure("stroke has too few moveTo floats") }
        guard let radius = withRadius ? move[m + 2] : constant else { throw ItemFailure("stroke piece without a radius or a pen width") }
        pieces.append(GNStroke(color: color, start: GNNode(x: move[m] + dx, y: move[m + 1] + dy, r: radius), segments: []))
        m += withRadius ? 3 : 2
      case 1, 3:
        let withRadius = command == 3
        guard !pieces.isEmpty else { throw ItemFailure("stroke has a quadTo before a moveTo") }
        guard q + (withRadius ? 6 : 4) <= quads.count else { throw ItemFailure("stroke has too few quad floats") }
        guard let controlR = withRadius ? quads[q + 4] : constant, let endR = withRadius ? quads[q + 5] : constant else { throw ItemFailure("stroke piece without a radius or a pen width") }
        pieces[pieces.count - 1].segments.append((control: GNNode(x: quads[q] + dx, y: quads[q + 1] + dy, r: controlR), end: GNNode(x: quads[q + 2] + dx, y: quads[q + 3] + dy, r: endR)))
        q += withRadius ? 6 : 4
      default:
        throw ItemFailure("stroke has the path command \(command)")
      }
    }
    guard m == move.count, q == quads.count else { throw ItemFailure("stroke's path commands do not use all of its floats") }
    return pieces.map { .stroke($0) }
  }
}

/// The pen's shapes and the highlighter, one tpl layout (no class number):
///
///     vuA(v)A(S(uu))A(S(uuuu))vA(f)
///     version(2) | header float = the pen's diameter | commands | points (x, y) | quads (control x, y, end x, y) | ...
///
/// With commands, the item is a path (the highlighter: width 20, colour alpha 0.5, item field 5 = 1): 0 moveTo takes a point, 1 quadTo takes a quad, each moveTo starts a piece.
/// Without, the geometry is in item field 9, whose first field says the shape:
///   1  the points of a polyline (two points are a straight line; a rectangle drawn as a polygon is five),
///   3  a rectangle: its centre and its size (checked on a UML page: it frames the class boxes exactly),
///   4  a circle: its centre, its radii and its turn (the radii are radii: drawn so, it lies on the hand-drawn circle it replaced).
/// Field 15 is the pen's diameter. Field 2 (three points) appears only in erased items, so it is not read; any other shape is left out and reported.
public struct ShapeItemDecoder: ItemDecoder {
  public static let format = "vuA(v)A(S(uu))A(S(uuuu))vA(f)"
  public let name = "shape or highlighter path"
  public init() {}

  public func claims(_ item: RawItem, format: String) -> Bool { item.kind == nil && format == Self.format }

  public func decode(_ item: RawItem, image: TplImage) throws -> [GNContent] {
    guard let color = item.color else { throw ItemFailure("shape without a colour") }
    var r = image.reader()
    let version = try r.u16()
    guard version == 2 else { throw ItemFailure("shape layout version \(version)") }
    let diameter = try r.f32()
    let commands = try r.u16Array()
    let points = try r.floatStructArray(width: 2)
    let quads = try r.floatStructArray(width: 4)
    let o = item.offset
    if !commands.isEmpty { return try path(commands, points: points, quads: quads, diameter: diameter, color: color, offset: o) }
    guard let geometry = try item.message.message(9) else { throw ItemFailure("shape without its geometry (field 9)") }
    guard let width = geometry.float(15), width.isFinite, width > 0 else { throw ItemFailure("shape without a width") }
    func point(_ m: ProtoMessage) -> GNPoint { GNPoint(Double(m.float(1) ?? 0) + o.x, Double(m.float(2) ?? 0) + o.y) }
    if geometry.has(1) {
      let line = try (geometry.message(1)?.messages(1) ?? []).map(point)
      switch line.count {
      case 0, 1: throw ItemFailure("line with \(line.count) points")
      case 2: return [.line(GNLine(color: color, from: line[0], to: line[1], width: Double(width)))]
      default: return [.polyline(GNPolyline(color: color, points: line, width: Double(width)))]
      }
    }
    if let rectangle = try geometry.message(3) {
      guard rectangle.numbers == [1, 2], let c = try rectangle.message(1), let s = try rectangle.message(2) else { throw ItemFailure("rectangle that is not just a centre and a size (fields \(rectangle.numbers))") }
      let centre = point(c)
      let w = Double(s.float(1) ?? 0), h = Double(s.float(2) ?? 0)
      guard w >= 0, h >= 0, w.isFinite, h.isFinite else { throw ItemFailure("rectangle with a negative size") }
      let corners = [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1), (-1, -1)].map { GNPoint(centre.x + $0.0 * w / 2, centre.y + $0.1 * h / 2) }
      return [.polyline(GNPolyline(color: color, points: corners, width: Double(width)))]
    }
    if let circle = try geometry.message(4) {
      guard Set(circle.numbers).isSubset(of: [1, 2, 3]), let c = try circle.message(1), let radii = try circle.message(2) else { throw ItemFailure("circle with fields \(circle.numbers)") }
      let rx = Double(radii.float(1) ?? 0), ry = Double(radii.float(2) ?? 0)
      guard rx > 0, ry > 0, rx.isFinite, ry.isFinite else { throw ItemFailure("circle without radii") }
      return [.ellipse(GNEllipse(color: color, center: point(c), radii: GNPoint(rx, ry), angle: Double(circle.float(3) ?? 0), width: Double(width)))]
    }
    throw ItemFailure("shape geometry with fields \(geometry.numbers) (not a line, rectangle or circle)")
  }

  private func path(_ commands: [UInt16], points: [Float], quads: [Float], diameter: Float, color: GNColor, offset o: GNPoint) throws -> [GNContent] {
    guard diameter.isFinite, diameter > 0 else { throw ItemFailure("path without a pen width") }
    guard (points + quads).allSatisfy({ $0.isFinite }) else { throw ItemFailure("path holds a non-finite number") }
    let r = diameter / 2
    let dx = Float(o.x), dy = Float(o.y)
    var pieces: [GNStroke] = []
    var p = 0, q = 0
    for command in commands {
      switch command {
      case 0:
        guard p + 2 <= points.count else { throw ItemFailure("path has too few points") }
        pieces.append(GNStroke(color: color, start: GNNode(x: points[p] + dx, y: points[p + 1] + dy, r: r), segments: []))
        p += 2
      case 1:
        guard !pieces.isEmpty else { throw ItemFailure("path has a quadTo before a moveTo") }
        guard q + 4 <= quads.count else { throw ItemFailure("path has too few quads") }
        pieces[pieces.count - 1].segments.append((control: GNNode(x: quads[q] + dx, y: quads[q + 1] + dy, r: r), end: GNNode(x: quads[q + 2] + dx, y: quads[q + 3] + dy, r: r)))
        q += 4
      default:
        throw ItemFailure("path has the command \(command)")
      }
    }
    guard p == points.count, q == quads.count else { throw ItemFailure("path's commands do not use all of its points") }
    return pieces.map { .stroke($0) }
  }
}
