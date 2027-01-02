import Foundation
import InkCore

/// A point of a freehand stroke: page units, and the pen pressure 0...1 when the model gave one.
public struct PenPoint: Equatable {
  public var x: Double
  public var y: Double
  public var pressure: Double?

  public init(x: Double, y: Double, pressure: Double? = nil) {
    self.x = x
    self.y = y
    self.pressure = pressure
  }
}

public enum TextAlign: Equatable {
  case left
  /// `x` of the text is its middle.
  case center
}

public struct TextSpec: Equatable {
  public var x: Double
  public var y: Double
  public var size: Double
  public var text: String
  public var maxWidth: Double?
  public var align: TextAlign

  public init(x: Double, y: Double, size: Double, text: String, maxWidth: Double? = nil, align: TextAlign = .left) {
    self.x = x
    self.y = y
    self.size = size
    self.text = text
    self.maxWidth = maxWidth
    self.align = align
  }
}

/// Text inside a rect, ellipse or diamond: centred in it, shrunk or wrapped to fit. `size` is the most it may be (nil: a default).
public struct BoxLabel: Equatable {
  public var text: String
  public var size: Double?

  public init(text: String, size: Double? = nil) {
    self.text = text
    self.size = size
  }
}

public struct GraphSpec: Equatable {
  public var frame: Rect
  public var xRange: ClosedRange<Double>
  public var yRange: ClosedRange<Double>
  public var functions: [String]
  public var axes: Bool

  public init(frame: Rect, xRange: ClosedRange<Double>, yRange: ClosedRange<Double>, functions: [String], axes: Bool = true) {
    self.frame = frame
    self.xRange = xRange
    self.yRange = yRange
    self.functions = functions
    self.axes = axes
  }
}

/// What an op draws. `unsupported` is an op kind this client does not know (answered "unsupported"); `malformed` is a known kind
/// whose fields are missing or of the wrong type (answered "invalid"). Neither is an error of the stream.
public enum OpShape: Equatable {
  case stroke([PenPoint])
  case line(from: Vec2, to: Vec2)
  case arrow(from: Vec2, to: Vec2)
  case rect(Rect, label: BoxLabel?)
  case ellipse(Rect, label: BoxLabel?)
  case diamond(Rect, label: BoxLabel?)
  case curve([Vec2])
  case text(TextSpec)
  case graph(GraphSpec)
  case highlight(Rect)
  case undo(ids: [String])
  case unsupported(kind: String)
  case malformed(reason: String)
}

/// One drawing step of the answer. Fields the contract does not know are ignored.
public struct AskOp: Equatable {
  public var shape: OpShape
  /// "RRGGBB" read to a colour; nil when absent or not a colour (the draft's own colour is used then).
  public var colorHex: UInt32?
  public var width: Double?
  /// 1-based page number; nil = the page that was asked about.
  public var page: Int?

  public init(shape: OpShape, colorHex: UInt32? = nil, width: Double? = nil, page: Int? = nil) {
    self.shape = shape
    self.colorHex = colorHex
    self.width = width
    self.page = page
  }

  /// Reads the op from a JSON value. Never fails: see `OpShape`. The names on the wire are all in this file.
  public init(json: JSONValue) {
    colorHex = json["color"]?.string.flatMap(AskOp.parseColor)
    width = json["width"]?.double
    page = json["page"]?.int
    guard json.object != nil else {
      shape = .malformed(reason: "not an object")
      return
    }
    guard let kind = json["k"]?.string else {
      shape = .malformed(reason: "no k")
      return
    }
    shape = AskOp.readShape(kind: kind, json: json)
  }

  static func parseColor(_ text: String) -> UInt32? {
    var s = text.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("#") { s.removeFirst() }
    if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
    guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
    return v
  }

  private static func readShape(kind: String, json: JSONValue) -> OpShape {
    func number(_ key: String) -> Double? { json[key]?.double }
    func point(_ key: String) -> Vec2? { json[key].flatMap(readPoint) }
    func frame() -> Rect? {
      guard let x = number("x"), let y = number("y"), let w = number("w"), let h = number("h") else { return nil }
      return Rect(x: x, y: y, width: w, height: h)
    }
    func missing(_ what: String) -> OpShape { .malformed(reason: "\(kind): \(what)") }

    switch kind {
    case "stroke":
      guard let list = json["points"]?.array else { return missing("no points") }
      var points: [PenPoint] = []
      points.reserveCapacity(min(list.count, 4096))
      for item in list {
        guard let p = readPenPoint(item) else { return missing("bad point") }
        points.append(p)
      }
      return .stroke(points)
    case "line", "arrow":
      guard let from = point("from"), let to = point("to") else { return missing("from/to") }
      return kind == "line" ? .line(from: from, to: to) : .arrow(from: from, to: to)
    case "rect", "ellipse", "diamond", "highlight":
      guard let frame = frame() else { return missing("x/y/w/h") }
      let label = json["text"]?.string.flatMap { $0.isEmpty ? nil : BoxLabel(text: $0, size: number("size")) }
      switch kind {
      case "rect": return .rect(frame, label: label)
      case "ellipse": return .ellipse(frame, label: label)
      case "diamond": return .diamond(frame, label: label)
      default: return .highlight(frame)
      }
    case "curve":
      guard let list = json["points"]?.array else { return missing("no points") }
      var points: [Vec2] = []
      points.reserveCapacity(min(list.count, 4096))
      for item in list {
        guard let p = readPoint(item) else { return missing("bad point") }
        points.append(p)
      }
      return .curve(points)
    case "text":
      guard let x = number("x"), let y = number("y"), let size = number("size"), let text = json["text"]?.string else {
        return missing("x/y/size/text")
      }
      let align: TextAlign = json["align"]?.string == "center" ? .center : .left
      return .text(TextSpec(x: x, y: y, size: size, text: text, maxWidth: number("maxWidth"), align: align))
    case "graph":
      guard let frame = frame(), let xr = json["xRange"].flatMap(readRange), let yr = json["yRange"].flatMap(readRange),
            let fns = json["fns"]?.array else { return missing("frame/ranges/fns") }
      let names = fns.compactMap { $0.string }
      guard names.count == fns.count else { return missing("fns must be strings") }
      return .graph(GraphSpec(frame: frame, xRange: xr, yRange: yr, functions: names, axes: json["axes"]?.bool ?? true))
    case "undo":
      guard let ids = json["ids"]?.array else { return missing("no ids") }
      return .undo(ids: ids.compactMap { $0.string })
    default:
      return .unsupported(kind: kind)
    }
  }

  private static func readPoint(_ value: JSONValue) -> Vec2? {
    guard let a = value.array, a.count >= 2, let x = a[0].double, let y = a[1].double else { return nil }
    return Vec2(x, y)
  }

  private static func readPenPoint(_ value: JSONValue) -> PenPoint? {
    guard let a = value.array, a.count >= 2, let x = a[0].double, let y = a[1].double else { return nil }
    return PenPoint(x: x, y: y, pressure: a.count >= 3 ? a[2].double : nil)
  }

  /// [a, b] in either order; a range that is a single value is refused (nothing to plot).
  private static func readRange(_ value: JSONValue) -> ClosedRange<Double>? {
    guard let a = value.array, a.count == 2, let lo = a[0].double, let hi = a[1].double else { return nil }
    guard lo.isFinite, hi.isFinite else { return nil }
    return min(lo, hi)...max(lo, hi)
  }
}
