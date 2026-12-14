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
  /// The item's content; nil for an item that is live but empty (a stroke with no path), which counts as nothing.
  func decode(_ item: RawItem, image: TplImage) throws -> GNContent?
}

public struct ItemDecoderRegistry {
  public let decoders: [ItemDecoder]
  public init(_ decoders: [ItemDecoder]) { self.decoders = decoders }

  /// What this build understands: variable-width strokes and straight lines.
  public static let standard = ItemDecoderRegistry([StrokeItemDecoder(), LineItemDecoder()])

  public func decoder(for item: RawItem, format: String) -> ItemDecoder? { decoders.first { $0.claims(item, format: format) } }
}

/// `PVariableWidthStroke` (class 1): a centre line, a radius at every node, and the fill outline Goodnotes precomputes (not read).
///
///     vA(v)A(u)A(u)A(v)A(v)A(u)A(u)A(u)A(u)A(v)
///     version(2) | commands: 0 moveTo, 1 quadTo | moveTo (x, y, r) | quads (control x, y, r, end x, y, r each) | outline: the rest
public struct StrokeItemDecoder: ItemDecoder {
  public static let format = "vA(v)A(u)A(u)A(v)A(v)A(u)A(u)A(u)A(u)A(v)"
  public let name = "variable-width stroke"
  public init() {}

  public func claims(_ item: RawItem, format: String) -> Bool { item.kind == 1 && format == Self.format }

  public func decode(_ item: RawItem, image: TplImage) throws -> GNContent? {
    guard let color = item.color else { throw ItemFailure("stroke without a colour") }
    var r = image.reader()
    let version = try r.u16()
    guard version == 2 else { throw ItemFailure("stroke layout version \(version)") }
    let commands = try r.u16Array()
    let move = try r.floatArray()
    let quads = try r.floatArray()
    if commands.isEmpty { return nil }
    guard commands[0] == 0, move.count == 3 else { throw ItemFailure("stroke does not start with one moveTo") }
    guard commands.dropFirst().allSatisfy({ $0 == 1 }) else { throw ItemFailure("stroke has a command other than moveTo, quadTo (or a second moveTo)") }
    guard quads.count == (commands.count - 1) * 6 else { throw ItemFailure("stroke has \(quads.count) quad floats for \(commands.count - 1) quads") }
    guard (move + quads).allSatisfy({ $0.isFinite }) else { throw ItemFailure("stroke holds a non-finite number") }
    let dx = Float(item.offset.x), dy = Float(item.offset.y)
    let segments = stride(from: 0, to: quads.count, by: 6).map { i in
      (control: GNNode(x: quads[i] + dx, y: quads[i + 1] + dy, r: quads[i + 2]), end: GNNode(x: quads[i + 3] + dx, y: quads[i + 4] + dy, r: quads[i + 5]))
    }
    return .stroke(GNStroke(color: color, start: GNNode(x: move[0] + dx, y: move[1] + dy, r: move[2]), segments: segments))
  }
}

/// The straight-line shape (no class number): the tpl image holds a pen width and empty path arrays, the two end points and the width are in item field 9
/// (field 1: two points, each x = field 1, y = field 2; field 15: the width). Both points move with the item's offset (field 6).
///
///     vuA(v)A(S(uu))A(S(uuuu))vA(f)
public struct LineItemDecoder: ItemDecoder {
  public static let format = "vuA(v)A(S(uu))A(S(uuuu))vA(f)"
  public let name = "straight line"
  public init() {}

  public func claims(_ item: RawItem, format: String) -> Bool { item.kind == nil && format == Self.format }

  public func decode(_ item: RawItem, image: TplImage) throws -> GNContent? {
    guard let color = item.color else { throw ItemFailure("line without a colour") }
    guard let geometry = try item.message.message(9) else { throw ItemFailure("line without its geometry (field 9)") }
    let points = try (geometry.message(1)?.messages(1) ?? []).map { m -> GNPoint in
      guard let x = m.float(1), let y = m.float(2) else { throw ItemFailure("line point without both coordinates") }
      return GNPoint(Double(x), Double(y))
    }
    guard points.count == 2 else { throw ItemFailure("line with \(points.count) points") }
    let o = item.offset
    let moved = points.map { GNPoint($0.x + o.x, $0.y + o.y) }
    guard let width = geometry.float(15), width.isFinite, width > 0 else { throw ItemFailure("line without a width") }
    return .line(GNLine(color: color, from: moved[0], to: moved[1], width: Double(width)))
  }
}
