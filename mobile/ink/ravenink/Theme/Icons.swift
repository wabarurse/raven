import SwiftUI

/// The mockup's inline SVG line icons, drawn from their path data: 24 x 24 view box, a 1.5 stroke, round caps and joins, scaled to `size`.
struct InkIcon: View {
  let name: String
  var size: CGFloat = 22
  var strokeWidth: CGFloat = 1.5
  var filled = false

  var body: some View {
    let scale = size / 24
    let path = SVGPathParser.path(IconPaths.data[name] ?? "").applying(CGAffineTransform(scaleX: scale, y: scale))
    ZStack {
      if filled { path.fill() }
      if name == "more" {
        path.stroke(style: StrokeStyle(lineWidth: 2.2 * scale, lineCap: .round, lineJoin: .round))
      } else {
        path.stroke(style: StrokeStyle(lineWidth: strokeWidth * scale, lineCap: .round, lineJoin: .round))
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

enum IconPaths {
  static let data: [String: String] = [
    "back": "M15 5l-7 7 7 7", "chev": "M6 9l6 6 6-6", "chevr": "M9 6l6 6-6 6",
    "pen": "M4 20l1.2-4.2L16.6 4.4a2.1 2.1 0 013 3L8.2 18.8z M14.5 6.5l3 3",
    "er": "M8.5 20H20 M4.6 14.9l9-9.3a2 2 0 012.8 0l3 3a2 2 0 010 2.8L11 20H8.3l-3.7-3.7a1.4 1.4 0 010-1.4z M9.5 10l6.5 6.5",
    "las": "M12 4c4.9 0 8.5 2 8.5 4.8S16.9 13.6 12 13.6 3.5 11.6 3.5 8.8 7.1 4 12 4z M8.2 13.2c-1.2 2-.9 4.2.8 4.9 1.5.6 3-.1 3.1-1.6",
    "img": "M4 5h16v14H4z M4 16.5l5-5 4 4 3-3 4 4 M15.5 9.5h.01",
    "pdf": "M7 3h7l5 5v13H7z M14 3v5h5 M12 12v6 M9 15h6",
    "doc": "M7 3h7l5 5v13H7z M14 3v5h5",
    "undo": "M9 14L4 9l5-5 M4 9h10a6 6 0 010 12h-3", "redo": "M15 14l5-5-5-5 M20 9H10a6 6 0 000 12h3",
    "tpl": "M4 4h16v16H4z M4 10h16 M10 4v16", "pages": "M8 3h12v14H8z M4 7v14h12",
    "search": "M11 4a7 7 0 100 14 7 7 0 000-14z M20 20l-4-4", "plus": "M12 5v14 M5 12h14",
    "bm": "M7 3h10v18l-5-4-5 4z", "clock": "M12 3a9 9 0 100 18 9 9 0 000-18z M12 7v5l3 2",
    "grid": "M4 4h6v6H4z M14 4h6v6h-6z M4 14h6v6H4z M14 14h6v6h-6z",
    "cok": "M7 18a4 4 0 01-.5-8 5.5 5.5 0 0110.8 1A3.5 3.5 0 0117 18z M9.5 13l2 2 3.5-4",
    "cup": "M7 18a4 4 0 01-.5-8 5.5 5.5 0 0110.8 1A3.5 3.5 0 0117 18z M12 16v-5 M9.5 13L12 10.5 14.5 13",
    "coff": "M3 3l18 18 M7 18a4 4 0 01-.5-8c.2-.7.5-1.2 1-1.8 M10 6a5.5 5.5 0 017.3 5A3.5 3.5 0 0118 18H11",
    "up": "M12 19V5 M5 12l7-7 7 7",
    "x": "M6 6l12 12 M18 6L6 18", "check": "M5 12.5l4.5 4.5L19 7.5",
    "trash": "M4 7h16 M9 7V4h6v3 M6 7l1 14h10l1-14 M10 11v6 M14 11v6",
    "more": "M5 12h.01 M12 12h.01 M19 12h.01",
    "grip": "M9 6h.01 M15 6h.01 M9 12h.01 M15 12h.01 M9 18h.01 M15 18h.01",
    "hand": "M8 12V5.5a1.5 1.5 0 013 0V11 M11 10V4.5a1.5 1.5 0 013 0V11 M14 10.5V6a1.5 1.5 0 013 0v8c0 4-2 6-5.5 6S7 18 6 15.5L4.5 12A1.5 1.5 0 017 10.5L8 12",
    "sliders": "M4 7h10 M18 7h2 M4 17h2 M10 17h10 M16 5v4 M8 15v4",
    "copy": "M9 9h11v11H9z M5 15V4h11",
    "enter": "M20 6v6a2 2 0 01-2 2H5 M9 10l-4 4 4 4",
    "newpage": "M7 3h7l5 5v13H7z M14 3v5h5 M12 12v6 M9 15h6",
    "gauge": "M4.5 17a7.5 7.5 0 0115 0 M12 17l3.5-5 M12 17h.01 M6.2 12.2l1 .7 M12 8.5v1.2 M17.8 12.2l-1 .7",
    "share": "M12 15V4 M8 8l4-4 4 4 M6 11H5v9h14v-9h-1",
    "scan": "M4 8V4h4 M16 4h4v4 M20 16v4h-4 M8 20H4v-4 M7 12h10",
  ]
}

/// A small SVG path-data parser (M L H V C S Q T A Z, absolute and relative; arc flags may be written without a separator, as the icons do).
enum SVGPathParser {
  static func path(_ d: String) -> Path {
    var path = Path()
    var scanner = Scanner2(Array(d.unicodeScalars))
    var command: Character = "M"
    var current = CGPoint.zero, start = CGPoint.zero
    var lastControl: CGPoint?
    var previous: Character = "M"

    while true {
      scanner.skipSeparators()
      guard !scanner.atEnd else { break }
      if let c = scanner.command() { command = c }
      let relative = command.isLowercase
      let upper = Character(command.uppercased())
      func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y) }
      switch upper {
      case "M":
        guard let x = scanner.number(), let y = scanner.number() else { return path }
        current = point(x, y); start = current
        path.move(to: current)
        command = relative ? "l" : "L"
        lastControl = nil
      case "L":
        guard let x = scanner.number(), let y = scanner.number() else { return path }
        current = point(x, y); path.addLine(to: current); lastControl = nil
      case "H":
        guard let x = scanner.number() else { return path }
        current = CGPoint(x: relative ? current.x + x : x, y: current.y); path.addLine(to: current); lastControl = nil
      case "V":
        guard let y = scanner.number() else { return path }
        current = CGPoint(x: current.x, y: relative ? current.y + y : y); path.addLine(to: current); lastControl = nil
      case "C":
        guard let x1 = scanner.number(), let y1 = scanner.number(), let x2 = scanner.number(), let y2 = scanner.number(), let x = scanner.number(), let y = scanner.number() else { return path }
        let c2 = point(x2, y2), end = point(x, y)
        path.addCurve(to: end, control1: point(x1, y1), control2: c2); current = end; lastControl = c2
      case "S":
        guard let x2 = scanner.number(), let y2 = scanner.number(), let x = scanner.number(), let y = scanner.number() else { return path }
        let reflected = ("CS".contains(Character(previous.uppercased())) && lastControl != nil) ? CGPoint(x: 2 * current.x - lastControl!.x, y: 2 * current.y - lastControl!.y) : current
        let c2 = point(x2, y2), end = point(x, y)
        path.addCurve(to: end, control1: reflected, control2: c2); current = end; lastControl = c2
      case "Q":
        guard let x1 = scanner.number(), let y1 = scanner.number(), let x = scanner.number(), let y = scanner.number() else { return path }
        let c = point(x1, y1), end = point(x, y)
        path.addQuadCurve(to: end, control: c); current = end; lastControl = c
      case "T":
        guard let x = scanner.number(), let y = scanner.number() else { return path }
        let reflected = ("QT".contains(Character(previous.uppercased())) && lastControl != nil) ? CGPoint(x: 2 * current.x - lastControl!.x, y: 2 * current.y - lastControl!.y) : current
        let end = point(x, y)
        path.addQuadCurve(to: end, control: reflected); current = end; lastControl = reflected
      case "A":
        guard let rx = scanner.number(), let ry = scanner.number(), let rotation = scanner.number(), let large = scanner.flag(), let sweep = scanner.flag(), let x = scanner.number(), let y = scanner.number() else { return path }
        let end = point(x, y)
        arc(&path, from: current, to: end, rx: rx, ry: ry, rotation: rotation, large: large, sweep: sweep)
        current = end; lastControl = nil
      case "Z":
        path.closeSubpath(); current = start; lastControl = nil
      default:
        return path
      }
      previous = command
    }
    return path
  }

  /// Walks the path data: commands, numbers (a sign or a second decimal point starts a new one) and arc flags (one digit each).
  private struct Scanner2 {
    let scalars: [Unicode.Scalar]
    var index = 0
    init(_ scalars: [Unicode.Scalar]) { self.scalars = scalars }
    var atEnd: Bool { index >= scalars.count }

    mutating func skipSeparators() { while index < scalars.count, scalars[index] == " " || scalars[index] == "," || scalars[index] == "\n" || scalars[index] == "\t" { index += 1 } }

    mutating func command() -> Character? {
      guard index < scalars.count, CharacterSet.letters.contains(scalars[index]), scalars[index] != "e", scalars[index] != "E" else { return nil }
      defer { index += 1 }
      return Character(scalars[index])
    }

    mutating func flag() -> Bool? {
      skipSeparators()
      guard index < scalars.count, scalars[index] == "0" || scalars[index] == "1" else { return nil }
      defer { index += 1 }
      return scalars[index] == "1"
    }

    mutating func number() -> CGFloat? {
      skipSeparators()
      var text = ""
      var seenDot = false, seenExp = false
      while index < scalars.count {
        let s = scalars[index]
        if (s == "-" || s == "+") && (text.isEmpty || text.hasSuffix("e") || text.hasSuffix("E")) { text.unicodeScalars.append(s) }
        else if s == "." && !seenDot && !seenExp { seenDot = true; text.unicodeScalars.append(s) }
        else if CharacterSet.decimalDigits.contains(s) { text.unicodeScalars.append(s) }
        else if (s == "e" || s == "E") && !seenExp && !text.isEmpty { seenExp = true; text.unicodeScalars.append(s) }
        else { break }
        index += 1
      }
      return Double(text).map { CGFloat($0) }
    }
  }

  /// SVG's endpoint arc to a centre-parameterised one (W3C F.6.5), drawn as an arc of the unit circle under an ellipse transform.
  private static func arc(_ path: inout Path, from p1: CGPoint, to p2: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat, rotation: CGFloat, large: Bool, sweep: Bool) {
    if p1 == p2 { return }
    var rx = abs(rxIn), ry = abs(ryIn)
    if rx == 0 || ry == 0 { path.addLine(to: p2); return }
    let phi = rotation * .pi / 180
    let cosPhi = cos(phi), sinPhi = sin(phi)
    let dx = (p1.x - p2.x) / 2, dy = (p1.y - p2.y) / 2
    let x1p = cosPhi * dx + sinPhi * dy
    let y1p = -sinPhi * dx + cosPhi * dy
    let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
    if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
    let numerator = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
    let denominator = rx * rx * y1p * y1p + ry * ry * x1p * x1p
    var coefficient = sqrt(max(0, numerator / denominator))
    if large == sweep { coefficient = -coefficient }
    let cxp = coefficient * (rx * y1p / ry)
    let cyp = coefficient * -(ry * x1p / rx)
    let cx = cosPhi * cxp - sinPhi * cyp + (p1.x + p2.x) / 2
    let cy = sinPhi * cxp + cosPhi * cyp + (p1.y + p2.y) / 2
    func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
      let dot = ux * vx + uy * vy
      let length = sqrt(ux * ux + uy * uy) * sqrt(vx * vx + vy * vy)
      var a = acos(max(-1, min(1, dot / length)))
      if ux * vy - uy * vx < 0 { a = -a }
      return a
    }
    let theta = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
    var delta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
    if !sweep && delta > 0 { delta -= 2 * .pi } else if sweep && delta < 0 { delta += 2 * .pi }
    let transform = CGAffineTransform(translationX: cx, y: cy).rotated(by: phi).scaledBy(x: rx, y: ry)
    path.addArc(center: .zero, radius: 1, startAngle: Angle(radians: theta), endAngle: Angle(radians: theta + delta), clockwise: !sweep, transform: transform)
  }
}
