import Foundation
import InkCore

/// One character of a stroke font: the polylines the pen draws and how far it moves on. Font units (1000 to the em), y DOWN, the baseline at
/// y = 0 (capitals reach about -690), x from the glyph's own left edge.
struct FontGlyph: Equatable {
  var advance: Double
  var strokes: [[Vec2]]

  func mapped(advance newAdvance: Double? = nil, _ f: (Vec2) -> Vec2) -> FontGlyph {
    FontGlyph(advance: newAdvance ?? advance, strokes: strokes.map { $0.map(f) })
  }
}

/// What text layout needs from a font, so the look of the writing can be swapped by swapping this one type.
protocol GlyphFont: AnyObject {
  /// The top of a line of text above its baseline (a negative y in font units) and the height of a line: `size` of a text op is the line
  /// height, so one font unit is `size / lineHeight`.
  var lineTop: Double { get }
  var lineHeight: Double { get }
  func hasGlyph(_ scalar: Unicode.Scalar) -> Bool
  /// The glyph to draw for a character: its own, else the same without its accent, else a "?".
  func glyph(for scalar: Unicode.Scalar) -> FontGlyph
}

/// The bundled single-line font: EMS Tech (a handwriting-like single-line font, SIL Open Font License) with Greek letters and the maths signs
/// borrowed from Hershey Simplex or drawn to match, and superscripts and subscripts made from the digits. `StrokeFontData` has the data and the
/// attributions, `StrokeFontLicenses` the notices to show. No network.
final class StrokeFont: GlyphFont {
  static let standard = StrokeFont()

  let lineTop = -880.0
  let lineHeight = 1250.0

  private var glyphs: [UInt32: FontGlyph] = [:]
  private var missing = FontGlyph(advance: 400, strokes: [])

  init(data: [(UInt32, Double, String)] = StrokeFontData.glyphs) {
    for (scalar, advance, paths) in data { glyphs[scalar] = StrokeFont.parse(advance: advance, paths: paths) }
    compose()
    missing = glyphs[0x3F] ?? missing
  }

  var scalars: [UInt32] { glyphs.keys.sorted() }

  func glyph(_ scalar: UInt32) -> FontGlyph? { glyphs[scalar] }

  func hasGlyph(_ scalar: Unicode.Scalar) -> Bool { glyphs[scalar.value] != nil }

  func glyph(for scalar: Unicode.Scalar) -> FontGlyph {
    if let g = glyphs[scalar.value] { return g }
    for base in String(scalar).decomposedStringWithCanonicalMapping.unicodeScalars where base.properties.generalCategory != .nonspacingMark {
      if let g = glyphs[base.value] { return g }
    }
    return missing
  }

  /// "x,y x,y;x,y" (y up in the data) to strokes (y down).
  static func parse(advance: Double, paths: String) -> FontGlyph {
    let strokes: [[Vec2]] = paths.split(separator: ";").map { path in
      path.split(separator: " ").compactMap { pair in
        let parts = pair.split(separator: ",")
        guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) else { return nil }
        return Vec2(x, -y)
      }
    }
    return FontGlyph(advance: advance, strokes: strokes.filter { !$0.isEmpty })
  }

  // MARK: What the data lacks

  private func compose() {
    let digits = Array("0123456789").map { $0.unicodeScalars.first!.value }
    let supers: [UInt32] = [0x2070, 0xB9, 0xB2, 0xB3, 0x2074, 0x2075, 0x2076, 0x2077, 0x2078, 0x2079]
    let subs: [UInt32] = Array(0x2080...0x2089)
    for (i, d) in digits.enumerated() {
      guard let base = glyphs[d] else { continue }
      glyphs[supers[i]] = StrokeFont.raised(base)
      glyphs[subs[i]] = StrokeFont.lowered(base)
    }
    let marks: [(base: Unicode.Scalar, sup: UInt32, sub: UInt32?)] = [
      ("+", 0x207A, 0x208A), ("-", 0x207B, 0x208B), ("=", 0x207C, 0x208C), ("(", 0x207D, 0x208D), (")", 0x207E, 0x208E),
      ("n", 0x207F, 0x2099), ("x", 0x2E3, 0x2093), ("i", 0x2071, 0x1D62), ("a", 0x1D43, 0x2090), ("m", 0x1D50, 0x2098), ("t", 0x1D57, 0x209C),
    ]
    for mark in marks {
      guard let base = glyphs[mark.base.value] else { continue }
      glyphs[mark.sup] = StrokeFont.raised(base)
      if let sub = mark.sub { glyphs[sub] = StrokeFont.lowered(base) }
    }
  }

  private static let scriptScale = 0.6
  /// A script glyph is drawn with the pen of the full size, so it gets more room than its scaled width: two subscript digits must not run together.
  private static let scriptSpacing = 1.35

  private static func raised(_ g: FontGlyph) -> FontGlyph {
    g.mapped(advance: g.advance * scriptScale * scriptSpacing) { Vec2($0.x * scriptScale, $0.y * scriptScale - 330) }
  }

  private static func lowered(_ g: FontGlyph) -> FontGlyph {
    g.mapped(advance: g.advance * scriptScale * scriptSpacing) { Vec2($0.x * scriptScale, $0.y * scriptScale + 130) }
  }
}

/// Turns a text into the characters to lay out: typographic lookalikes the font has no glyph for become their plain equivalents (a circle is a small o, a dotted
/// bar is a bar), control characters other than newline go, any other whitespace is a space, and a sign the font has no glyph for (an emoji, a box-drawing line, a
/// shape) is left out: a "?" or an empty box would say something that was not written. A letter of a script the font lacks is still a "?".
enum TextNormalizer {
  static func characters(of text: String, font: GlyphFont) -> [Unicode.Scalar] {
    var out: [Unicode.Scalar] = []
    for scalar in text.unicodeScalars {
      if scalar == "\n" {
        out.append(scalar)
      } else if scalar == "\t" {
        out.append(contentsOf: "  ".unicodeScalars)
      } else if scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format || scalar == "\u{FE0F}" {
        continue
      } else if !font.hasGlyph(scalar), let replacement = plain[scalar.value] {
        out.append(contentsOf: replacement.unicodeScalars)
      } else if scalar.properties.isWhitespace {
        out.append(" ")
      } else if !font.hasGlyph(scalar), isSign(scalar) {
        continue
      } else {
        out.append(scalar)
      }
    }
    return out
  }

  private static func isSign(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation,
         .connectorPunctuation, .otherPunctuation: return true
    default: return false
    }
  }

  private static let plain: [UInt32: String] = {
    var table: [UInt32: String] = [:]
    for s in "\u{2018}\u{2019}\u{201A}\u{2032}\u{02BC}" { table[s.unicodeScalars.first!.value] = "'" }
    for s in "\u{201C}\u{201D}\u{201E}\u{2033}" { table[s.unicodeScalars.first!.value] = "\"" }
    for s in "\u{2010}\u{2011}\u{2012}\u{2013}\u{2014}\u{2015}\u{2212}" { table[s.unicodeScalars.first!.value] = "-" }
    let more: [UInt32: String] = [
      0x2026: "...", 0x2022: "*", 0x2219: "\u{B7}", 0x22C5: "\u{B7}", 0x2206: "\u{394}", 0x2126: "\u{3A9}", 0x2194: "<->", 0x2016: "||", 0x2044: "/", 0x2215: "/", 0x21D4: "<=>", 0x226A: "<<", 0x226B: ">>",
      0xB5: "\u{3BC}", 0x3C2: "\u{3C3}", 0x3D5: "\u{3C6}", 0x3D1: "\u{3B8}", 0x3F5: "\u{3B5}", 0x2113: "l", 0x2103: "\u{B0}C", 0x2109: "\u{B0}F",
      0x2153: "1/3", 0x2154: "2/3", 0x2245: "\u{2248}", 0x2A7D: "\u{2264}", 0x2A7E: "\u{2265}", 0x2715: "x", 0x2713: "v", 0x2714: "v",
    ]
    table.merge(more) { $1 }
    let near: [(String, String)] = [
      ("\u{25CB}\u{2218}\u{25E6}\u{25EF}\u{26AA}", "o"), ("\u{25CF}\u{25A0}\u{25AA}\u{2B24}", "*"), ("\u{25B6}\u{25BA}\u{25B8}", ">"), ("\u{25C0}\u{25C4}\u{25C2}", "<"),
      ("\u{25B2}\u{25B3}\u{25B4}", "^"), ("\u{25BC}\u{25BD}\u{25BE}", "v"),
      ("\u{2502}\u{2503}\u{2506}\u{2507}\u{250A}\u{250B}\u{254E}\u{254F}\u{00A6}\u{23D0}", "|"), ("\u{2500}\u{2501}\u{2504}\u{2505}\u{2508}\u{2509}\u{254C}\u{254D}", "-"),
    ]
    for (signs, plainText) in near { for sign in signs.unicodeScalars { table[sign.value] = plainText } }
    return table
  }()
}
