import Foundation
import InkCore

/// Lays text out with the stroke font: wraps at `maxWidth` (at spaces; a word wider than the line is broken), starts a line at every "\n",
/// and returns the pen paths in page units. `size` is the line height; `(x, y)` the top left of the first line. No fraction layout.
struct TextLayout {
  static let maximumLines = 80
  static let slanted: Set<Character> = ["/", "\\", "|"]

  let font: GlyphFont

  init(font: GlyphFont = StrokeFont.standard) { self.font = font }

  /// A character ready to be placed: its glyph (looked up once) and how wide it is in font units.
  struct Letter {
    var glyph: FontGlyph
    var isSpace = false
    var isNewline = false
    /// The character, for the one kerning rule: a slash, backslash or bar next to its twin needs room (`//` must not run into one thick bar).
    var character: Character?
  }

  /// The pen paths. `(x, y)` is the top left of the first line, or its top middle when centred.
  func polylines(text: String, x: Double, y: Double, size: Double, maxWidth: Double, align: TextAlign = .left) -> [[Vec2]] {
    place(wrap(letters(text), width: maxWidth * font.lineHeight / size), x: x, y: y, size: size, align: align)
  }

  /// The text centred on `center`, at the biggest size (at most `size`) at which it fits `box` when wrapped to its width; at `minimum` it may be taller than the box.
  func polylines(text: String, centeredIn box: Vec2, at center: Vec2, size: Double, minimum: Double) -> (lines: [[Vec2]], size: Double) {
    let letters = letters(text)
    var size = size
    while true {
      let lines = wrap(letters, width: box.x * font.lineHeight / size)
      let height = Double(min(lines.count, TextLayout.maximumLines)) * size
      if height <= box.y || size <= minimum {
        return (place(lines, x: center.x, y: center.y - height / 2, size: size, align: .center), size)
      }
      size = max(size * 0.92, minimum)
    }
  }

  func letters(_ text: String) -> [Letter] {
    TextNormalizer.characters(of: text, font: font).map { Letter(glyph: font.glyph(for: $0), isSpace: $0 == " ", isNewline: $0 == "\n", character: Character($0)) }
  }

  private func width(_ letters: [Letter]) -> Double { letters.reduce(0) { $0 + $1.glyph.advance } }

  private func place(_ lines: [[Letter]], x: Double, y: Double, size: Double, align: TextAlign) -> [[Vec2]] {
    let scale = size / font.lineHeight
    var out: [[Vec2]] = []
    for (index, line) in lines.prefix(TextLayout.maximumLines).enumerated() {
      var pen = align == .center ? x - width(line) * scale / 2 : x
      let top = y + Double(index) * size
      var before: Character?
      for letter in line {
        if let c = letter.character, c == before, TextLayout.slanted.contains(c) { pen += letter.glyph.advance * scale * 0.35 }
        for stroke in letter.glyph.strokes {
          out.append(stroke.map { Vec2(pen + $0.x * scale, top + ($0.y - font.lineTop) * scale) })
        }
        pen += letter.glyph.advance * scale
        before = letter.character
      }
    }
    return out
  }

  /// The lines; `width` in font units. One pass over the letters, whatever the width: the text comes from the server.
  func wrap(_ letters: [Letter], width: Double) -> [[Letter]] {
    let width = width + 1e-6, space = Letter(glyph: font.glyph(for: " "), isSpace: true)
    var lines: [[Letter]] = []
    for paragraph in letters.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      var line: [Letter] = []
      var lineWidth = 0.0
      for word in paragraph.split(whereSeparator: \.isSpace) {
        if !line.isEmpty, word.reduce(lineWidth + space.glyph.advance, { $0 + $1.glyph.advance }) <= width {
          line.append(space)
          lineWidth += space.glyph.advance
        } else if !line.isEmpty {
          lines.append(line)
          line = []
          lineWidth = 0
        }
        for letter in word {
          if !line.isEmpty, lineWidth + letter.glyph.advance > width {
            lines.append(line)
            line = []
            lineWidth = 0
          }
          line.append(letter)
          lineWidth += letter.glyph.advance
        }
      }
      lines.append(line)
    }
    return lines
  }
}
