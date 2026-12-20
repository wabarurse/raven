import SwiftUI

/// The Lucide glyphs the raven app's notes screens use, drawn from
/// their SVG data (`@lucide/svelte` v1.47, ISC) so the native app shows the
/// same icons as the Svelte one instead of SF Symbols. 24×24 view box, 2px
/// round-capped strokes, scaled to the requested size like `<Icon size>`.
struct LucideIcon: View {
  let name: String
  var size: CGFloat = 17
  var strokeWidth: CGFloat = 2
  /// `fill="currentColor"` (the bookmarked row's little flag).
  var filled = false

  var body: some View {
    let scale = size / 24
    let path = Lucide.path(name).applying(CGAffineTransform(scaleX: scale, y: scale))
    ZStack {
      if filled { path.fill() }
      path.stroke(style: StrokeStyle(lineWidth: strokeWidth * scale, lineCap: .round, lineJoin: .round))
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

enum Lucide {
  private static var cache: [String: Path] = [:]
  private static let lock = NSLock()

  /// The glyph as a template image for UIKit (the editor's formatting bar).
  static func image(_ name: String, size: CGFloat, strokeWidth: CGFloat = 2) -> UIImage {
    let scale = size / 24
    var transform = CGAffineTransform(scaleX: scale, y: scale)
    let outline = path(name).cgPath.copy(using: &transform) ?? path(name).cgPath
    let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { context in
      let cg = context.cgContext
      cg.addPath(outline)
      cg.setLineWidth(strokeWidth * scale)
      cg.setLineCap(.round)
      cg.setLineJoin(.round)
      cg.setStrokeColor(UIColor.black.cgColor)
      cg.strokePath()
    }
    return image.withRenderingMode(.alwaysTemplate)
  }

  static func path(_ name: String) -> Path {
    lock.lock(); defer { lock.unlock() }
    if let hit = cache[name] { return hit }
    var path = Path()
    for (tag, attrs) in icons[name] ?? [] {
      switch tag {
      case "path": SVGPath.append(attrs["d"] ?? "", to: &path)
      case "circle":
        let cx = num(attrs["cx"]), cy = num(attrs["cy"]), r = num(attrs["r"])
        path.addEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
      case "line":
        path.move(to: CGPoint(x: num(attrs["x1"]), y: num(attrs["y1"])))
        path.addLine(to: CGPoint(x: num(attrs["x2"]), y: num(attrs["y2"])))
      case "rect":
        let rect = CGRect(x: num(attrs["x"]), y: num(attrs["y"]), width: num(attrs["width"]), height: num(attrs["height"]))
        let rx = num(attrs["rx"])
        if rx > 0 { path.addRoundedRect(in: rect, cornerSize: CGSize(width: rx, height: rx)) } else { path.addRect(rect) }
      case "polyline", "polygon":
        let pts = (attrs["points"] ?? "").split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
        for i in stride(from: 0, to: pts.count - 1, by: 2) {
          let p = CGPoint(x: pts[i], y: pts[i + 1])
          if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        if tag == "polygon" { path.closeSubpath() }
      default: break
      }
    }
    cache[name] = path
    return path
  }

  private static func num(_ s: String?) -> CGFloat { CGFloat(Double(s ?? "") ?? 0) }

  // swiftlint:disable line_length
  static let icons: [String: [(String, [String: String])]] = [
    "eye": [
      ("path", ["d": "M2.062 12.348a1 1 0 0 1 0-.696 10.75 10.75 0 0 1 19.876 0 1 1 0 0 1 0 .696 10.75 10.75 0 0 1-19.876 0"]),
      ("circle", ["cx": "12", "cy": "12", "r": "3"]),
    ],
    "italic": [
      ("line", ["x1": "19", "x2": "10", "y1": "4", "y2": "4"]),
      ("line", ["x1": "14", "x2": "5", "y1": "20", "y2": "20"]),
      ("line", ["x1": "15", "x2": "9", "y1": "4", "y2": "20"]),
    ],
    "list": [
      ("path", ["d": "M3 5h.01"]),
      ("path", ["d": "M3 12h.01"]),
      ("path", ["d": "M3 19h.01"]),
      ("path", ["d": "M8 5h13"]),
      ("path", ["d": "M8 12h13"]),
      ("path", ["d": "M8 19h13"]),
    ],
    "link": [
      ("path", ["d": "M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"]),
      ("path", ["d": "M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"]),
    ],
    "image": [
      ("rect", ["width": "18", "height": "18", "x": "3", "y": "3", "rx": "2", "ry": "2"]),
      ("circle", ["cx": "9", "cy": "9", "r": "2"]),
      ("path", ["d": "m21 15-3.086-3.086a2 2 0 0 0-2.828 0L6 21"]),
    ],
    "sliders-horizontal": [
      ("path", ["d": "M10 5H3"]),
      ("path", ["d": "M12 19H3"]),
      ("path", ["d": "M14 3v4"]),
      ("path", ["d": "M16 17v4"]),
      ("path", ["d": "M21 12h-9"]),
      ("path", ["d": "M21 19h-5"]),
      ("path", ["d": "M21 5h-7"]),
      ("path", ["d": "M8 10v4"]),
      ("path", ["d": "M8 12H3"]),
    ],
    "arrow-up-down": [
      ("path", ["d": "m21 16-4 4-4-4"]),
      ("path", ["d": "M17 20V4"]),
      ("path", ["d": "m3 8 4-4 4 4"]),
      ("path", ["d": "M7 4v16"]),
    ],
    "command": [
      ("path", ["d": "M15 6v12a3 3 0 1 0 3-3H6a3 3 0 1 0 3 3V6a3 3 0 1 0-3 3h12a3 3 0 1 0-3-3"]),
    ],
    "files": [
      ("path", ["d": "M15 2h-4a2 2 0 0 0-2 2v11a2 2 0 0 0 2 2h8a2 2 0 0 0 2-2V8"]),
      ("path", ["d": "M16.706 2.706A2.4 2.4 0 0 0 15 2v5a1 1 0 0 0 1 1h5a2.4 2.4 0 0 0-.706-1.706z"]),
      ("path", ["d": "M5 7a2 2 0 0 0-2 2v11a2 2 0 0 0 2 2h8a2 2 0 0 0 1.732-1"]),
    ],
    "search": [
      ("path", ["d": "m21 21-4.34-4.34"]),
      ("circle", ["cx": "11", "cy": "11", "r": "8"]),
    ],
    "bookmark": [
      ("path", ["d": "M17 3a2 2 0 0 1 2 2v15a1 1 0 0 1-1.496.868l-4.512-2.578a2 2 0 0 0-1.984 0l-4.512 2.578A1 1 0 0 1 5 20V5a2 2 0 0 1 2-2z"]),
    ],
    "file-plus-2": [
      ("path", ["d": "M11.35 22H6a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.706.706l3.588 3.588A2.4 2.4 0 0 1 20 8v5.35"]),
      ("path", ["d": "M14 2v5a1 1 0 0 0 1 1h5"]),
      ("path", ["d": "M14 19h6"]),
      ("path", ["d": "M17 16v6"]),
    ],
    "arrow-down-a-z": [
      ("path", ["d": "m3 16 4 4 4-4"]),
      ("path", ["d": "M7 20V4"]),
      ("path", ["d": "M20 8h-5"]),
      ("path", ["d": "M15 10V6.5a2.5 2.5 0 0 1 5 0V10"]),
      ("path", ["d": "M15 14h5l-5 6h5"]),
    ],
    "chevron-left": [
      ("path", ["d": "m15 18-6-6 6-6"]),
    ],
    "pen": [
      ("path", ["d": "M21.174 6.812a1 1 0 0 0-3.986-3.987L3.842 16.174a2 2 0 0 0-.5.83l-1.321 4.352a.5.5 0 0 0 .623.622l4.353-1.32a2 2 0 0 0 .83-.497z"]),
    ],
    "eraser": [
      ("path", ["d": "M21 21H8a2 2 0 0 1-1.42-.587l-3.994-3.999a2 2 0 0 1 0-2.828l10-10a2 2 0 0 1 2.829 0l5.999 6a2 2 0 0 1 0 2.828L12.834 21"]),
      ("path", ["d": "m5.082 11.09 8.828 8.828"]),
    ],
    "lasso": [
      ("path", ["d": "M3.704 14.467a10 8 0 1 1 3.115 2.375"]),
      ("path", ["d": "M7 22a5 5 0 0 1-2-3.994"]),
      ("circle", ["cx": "5", "cy": "16", "r": "2"]),
    ],
    "undo-2": [
      ("path", ["d": "M9 14 4 9l5-5"]),
      ("path", ["d": "M4 9h10.5a5.5 5.5 0 0 1 5.5 5.5a5.5 5.5 0 0 1-5.5 5.5H11"]),
    ],
    "redo-2": [
      ("path", ["d": "m15 14 5-5-5-5"]),
      ("path", ["d": "M20 9H9.5A5.5 5.5 0 0 0 4 14.5A5.5 5.5 0 0 0 9.5 20H13"]),
    ],
    "cloud": [
      ("path", ["d": "M17.5 19H9a7 7 0 1 1 6.71-9h1.79a4.5 4.5 0 1 1 0 9Z"]),
    ],
    "cloud-off": [
      ("path", ["d": "M10.94 5.274A7 7 0 0 1 15.71 10h1.79a4.5 4.5 0 0 1 4.222 6.057"]),
      ("path", ["d": "M18.796 18.81A4.5 4.5 0 0 1 17.5 19H9A7 7 0 0 1 5.79 5.78"]),
      ("path", ["d": "m2 2 20 20"]),
    ],
    "refresh-cw": [
      ("path", ["d": "M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8"]),
      ("path", ["d": "M21 3v5h-5"]),
      ("path", ["d": "M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16"]),
      ("path", ["d": "M8 16H3v5"]),
    ],
    "rotate-ccw": [
      ("path", ["d": "M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"]),
      ("path", ["d": "M3 3v5h5"]),
    ],
    "arrow-left": [
      ("path", ["d": "m12 19-7-7 7-7"]),
      ("path", ["d": "M19 12H5"]),
    ],
    "trash-2": [
      ("path", ["d": "M10 11v6"]),
      ("path", ["d": "M14 11v6"]),
      ("path", ["d": "M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6"]),
      ("path", ["d": "M3 6h18"]),
      ("path", ["d": "M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"]),
    ],
    "settings": [
      ("path", ["d": "M9.671 4.136a2.34 2.34 0 0 1 4.659 0 2.34 2.34 0 0 0 3.319 1.915 2.34 2.34 0 0 1 2.33 4.033 2.34 2.34 0 0 0 0 3.831 2.34 2.34 0 0 1-2.33 4.033 2.34 2.34 0 0 0-3.319 1.915 2.34 2.34 0 0 1-4.659 0 2.34 2.34 0 0 0-3.32-1.915 2.34 2.34 0 0 1-2.33-4.033 2.34 2.34 0 0 0 0-3.831A2.34 2.34 0 0 1 6.35 6.051a2.34 2.34 0 0 0 3.319-1.915"]),
      ("circle", ["cx": "12", "cy": "12", "r": "3"]),
    ],
    "x": [
      ("path", ["d": "M18 6 6 18"]),
      ("path", ["d": "m6 6 12 12"]),
    ],
    "scan-search": [
      ("path", ["d": "M3 7V5a2 2 0 0 1 2-2h2"]),
      ("path", ["d": "M17 3h2a2 2 0 0 1 2 2v2"]),
      ("path", ["d": "M21 17v2a2 2 0 0 1-2 2h-2"]),
      ("path", ["d": "M7 21H5a2 2 0 0 1-2-2v-2"]),
      ("circle", ["cx": "12", "cy": "12", "r": "3"]),
      ("path", ["d": "m16 16-1.9-1.9"]),
    ],
    "check": [
      ("path", ["d": "M20 6 9 17l-5-5"]),
    ],
    "share": [
      ("path", ["d": "M12 2v13"]),
      ("path", ["d": "m16 6-4-4-4 4"]),
      ("path", ["d": "M4 12v8a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-8"]),
    ],
    "layout-grid": [
      ("rect", ["width": "7", "height": "7", "x": "3", "y": "3", "rx": "1"]),
      ("rect", ["width": "7", "height": "7", "x": "14", "y": "3", "rx": "1"]),
      ("rect", ["width": "7", "height": "7", "x": "14", "y": "14", "rx": "1"]),
      ("rect", ["width": "7", "height": "7", "x": "3", "y": "14", "rx": "1"]),
    ],
    "ellipsis": [
      ("circle", ["cx": "12", "cy": "12", "r": "1"]),
      ("circle", ["cx": "19", "cy": "12", "r": "1"]),
      ("circle", ["cx": "5", "cy": "12", "r": "1"]),
    ],
    "plus": [
      ("path", ["d": "M5 12h14"]),
      ("path", ["d": "M12 5v14"]),
    ],
    "globe": [
      ("circle", ["cx": "12", "cy": "12", "r": "10"]),
      ("path", ["d": "M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20"]),
      ("path", ["d": "M2 12h20"]),
    ],
    "notebook-pen": [
      ("path", ["d": "M13.4 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-7.4"]),
      ("path", ["d": "M2 6h4"]),
      ("path", ["d": "M2 10h4"]),
      ("path", ["d": "M2 14h4"]),
      ("path", ["d": "M2 18h4"]),
      ("path", ["d": "M21.378 5.626a1 1 0 1 0-3.004-3.004l-5.01 5.012a2 2 0 0 0-.506.854l-.837 2.87a.5.5 0 0 0 .62.62l2.87-.837a2 2 0 0 0 .854-.506z"]),
    ],
    "pencil": [
      ("path", ["d": "M21.174 6.812a1 1 0 0 0-3.986-3.987L3.842 16.174a2 2 0 0 0-.5.83l-1.321 4.352a.5.5 0 0 0 .623.622l4.353-1.32a2 2 0 0 0 .83-.497z"]),
      ("path", ["d": "m15 5 4 4"]),
    ],
    "book-open": [
      ("path", ["d": "M12 5v16"]),
      ("path", ["d": "M20.001 19A2 2 0 0022 17V5a2 2 0 00-1.999-2L16 3.002A5 5 0 0012 5a5 5 0 00-4-2H4a2 2 0 00-2 2v12a2 2 0 001.999 2H8a5 5 0 014 2 5 5 0 014-2z"]),
    ],
    "bold": [
      ("path", ["d": "M6 12h9a4 4 0 0 1 0 8H7a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1h7a4 4 0 0 1 0 8"]),
    ],
    "heading-2": [
      ("path", ["d": "M4 12h8"]),
      ("path", ["d": "M4 18V6"]),
      ("path", ["d": "M12 18V6"]),
      ("path", ["d": "M21 18h-4c0-4 4-3 4-6 0-1.5-2-2.5-4-1"]),
    ],
    "list-todo": [
      ("path", ["d": "M13 5h8"]),
      ("path", ["d": "M13 12h8"]),
      ("path", ["d": "M13 19h8"]),
      ("path", ["d": "m3 17 2 2 4-4"]),
      ("rect", ["x": "3", "y": "4", "width": "6", "height": "6", "rx": "1"]),
    ],
    "paperclip": [
      ("path", ["d": "m16 6-8.414 8.586a2 2 0 0 0 2.829 2.829l8.414-8.586a4 4 0 1 0-5.657-5.657l-8.379 8.551a6 6 0 1 0 8.485 8.485l8.379-8.551"]),
    ],
    "chevrons-down": [
      ("path", ["d": "m7 6 5 5 5-5"]),
      ("path", ["d": "m7 13 5 5 5-5"]),
    ],
    "chevron-right": [
      ("path", ["d": "m9 18 6-6-6-6"]),
    ],
    "chevron-down": [
      ("path", ["d": "m6 9 6 6 6-6"]),
    ],
    "file-text": [
      ("path", ["d": "M6 22a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.704.706l3.588 3.588A2.4 2.4 0 0 1 20 8v12a2 2 0 0 1-2 2z"]),
      ("path", ["d": "M14 2v5a1 1 0 0 0 1 1h5"]),
      ("path", ["d": "M10 9H8"]),
      ("path", ["d": "M16 13H8"]),
      ("path", ["d": "M16 17H8"]),
    ],
    "file-image": [
      ("path", ["d": "M6 22a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.704.706l3.588 3.588A2.4 2.4 0 0 1 20 8v12a2 2 0 0 1-2 2z"]),
      ("path", ["d": "M14 2v5a1 1 0 0 0 1 1h5"]),
      ("circle", ["cx": "10", "cy": "12", "r": "2"]),
      ("path", ["d": "m20 17-1.296-1.296a2.41 2.41 0 0 0-3.408 0L9 22"]),
    ],
    "film": [
      ("rect", ["width": "18", "height": "18", "x": "3", "y": "3", "rx": "2"]),
      ("path", ["d": "M7 3v18"]),
      ("path", ["d": "M3 7.5h4"]),
      ("path", ["d": "M3 12h18"]),
      ("path", ["d": "M3 16.5h4"]),
      ("path", ["d": "M17 3v18"]),
      ("path", ["d": "M17 7.5h4"]),
      ("path", ["d": "M17 16.5h4"]),
    ],
    "download": [
      ("path", ["d": "M12 15V3"]),
      ("path", ["d": "M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"]),
      ("path", ["d": "m7 10 5 5 5-5"]),
    ],
  ]
  // swiftlint:enable line_length
}

/// A small SVG path-data parser: M L H V C S Q T A Z, absolute and relative.
enum SVGPath {
  static func append(_ d: String, to path: inout Path) {
    var tokens = tokenize(d)[...]
    var command: Character = "M"
    var current = CGPoint.zero
    var start = CGPoint.zero
    var lastControl: CGPoint?
    var lastCommand: Character = "M"

    func next() -> CGFloat? {
      guard let first = tokens.first, case .number(let value) = first else { return nil }
      tokens.removeFirst()
      return value
    }

    while let token = tokens.first {
      if case .command(let c) = token { command = c; tokens.removeFirst() }
      let relative = command.isLowercase
      let upper = Character(command.uppercased())
      func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y) }
      switch upper {
      case "M":
        guard let x = next(), let y = next() else { return }
        current = point(x, y); start = current
        path.move(to: current)
        // Subsequent pairs are implicit line-tos.
        command = relative ? "l" : "L"
        lastControl = nil
      case "L":
        guard let x = next(), let y = next() else { return }
        current = point(x, y); path.addLine(to: current); lastControl = nil
      case "H":
        guard let x = next() else { return }
        current = CGPoint(x: relative ? current.x + x : x, y: current.y); path.addLine(to: current); lastControl = nil
      case "V":
        guard let y = next() else { return }
        current = CGPoint(x: current.x, y: relative ? current.y + y : y); path.addLine(to: current); lastControl = nil
      case "C":
        guard let x1 = next(), let y1 = next(), let x2 = next(), let y2 = next(), let x = next(), let y = next() else { return }
        let c1 = point(x1, y1), c2 = point(x2, y2), end = point(x, y)
        path.addCurve(to: end, control1: c1, control2: c2); current = end; lastControl = c2
      case "S":
        guard let x2 = next(), let y2 = next(), let x = next(), let y = next() else { return }
        let reflect = ("CS".contains(Character(lastCommand.uppercased())) && lastControl != nil) ? CGPoint(x: 2 * current.x - lastControl!.x, y: 2 * current.y - lastControl!.y) : current
        let c2 = point(x2, y2), end = point(x, y)
        path.addCurve(to: end, control1: reflect, control2: c2); current = end; lastControl = c2
      case "Q":
        guard let x1 = next(), let y1 = next(), let x = next(), let y = next() else { return }
        let c = point(x1, y1), end = point(x, y)
        path.addQuadCurve(to: end, control: c); current = end; lastControl = c
      case "T":
        guard let x = next(), let y = next() else { return }
        let reflect = ("QT".contains(Character(lastCommand.uppercased())) && lastControl != nil) ? CGPoint(x: 2 * current.x - lastControl!.x, y: 2 * current.y - lastControl!.y) : current
        let end = point(x, y)
        path.addQuadCurve(to: end, control: reflect); current = end; lastControl = reflect
      case "A":
        guard let rx = next(), let ry = next(), let rot = next(), let large = next(), let sweep = next(), let x = next(), let y = next() else { return }
        let end = point(x, y)
        arc(&path, from: current, to: end, rx: rx, ry: ry, rotation: rot, large: large != 0, sweep: sweep != 0)
        current = end; lastControl = nil
      case "Z":
        path.closeSubpath(); current = start; lastControl = nil
      default:
        return
      }
      lastCommand = command
    }
  }

  private enum Token { case command(Character), number(CGFloat) }

  private static func tokenize(_ d: String) -> [Token] {
    var tokens: [Token] = []
    var number = ""
    func flush() {
      if !number.isEmpty, let value = Double(number) { tokens.append(.number(CGFloat(value))) }
      number = ""
    }
    for ch in d {
      if ch.isLetter && ch != "e" && ch != "E" {
        flush(); tokens.append(.command(ch))
      } else if ch == "," || ch == " " || ch == "\n" || ch == "\t" {
        flush()
      } else if ch == "-" && !number.isEmpty && !number.hasSuffix("e") && !number.hasSuffix("E") {
        flush(); number = "-"
      } else if ch == "." && number.contains(".") && !number.contains("e") {
        flush(); number = "."
      } else {
        number.append(ch)
      }
    }
    flush()
    return tokens
  }

  /// SVG endpoint arc → centre parameterisation (W3C F.6.5), drawn as an arc
  /// of the unit circle under an ellipse transform.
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
    let num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
    let den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
    var coef = sqrt(max(0, num / den))
    if large == sweep { coef = -coef }
    let cxp = coef * (rx * y1p / ry)
    let cyp = coef * -(ry * x1p / rx)
    let cx = cosPhi * cxp - sinPhi * cyp + (p1.x + p2.x) / 2
    let cy = sinPhi * cxp + cosPhi * cyp + (p1.y + p2.y) / 2
    func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
      let dot = ux * vx + uy * vy
      let len = sqrt(ux * ux + uy * uy) * sqrt(vx * vx + vy * vy)
      var a = acos(max(-1, min(1, dot / len)))
      if ux * vy - uy * vx < 0 { a = -a }
      return a
    }
    let theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
    var delta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
    if !sweep && delta > 0 { delta -= 2 * .pi } else if sweep && delta < 0 { delta += 2 * .pi }
    let transform = CGAffineTransform(translationX: cx, y: cy).rotated(by: phi).scaledBy(x: rx, y: ry)
    // Continues the current subpath (the arc starts where the pen is).
    path.addArc(center: .zero, radius: 1, startAngle: Angle(radians: theta1), endAngle: Angle(radians: theta1 + delta), clockwise: !sweep, transform: transform)
  }
}
