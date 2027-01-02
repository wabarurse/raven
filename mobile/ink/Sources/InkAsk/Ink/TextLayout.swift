import Foundation
import InkCore

/// Lays text out with the stroke font: wraps at `maxWidth` (at spaces; a word wider than the line is broken), starts a line at every "\n",
/// and returns the pen paths in page units. `size` is the line height; `(x, y)` the top left of the first line. No fraction layout.
struct TextLayout {
  static let maximumLines = 80

  enum Alignment: Equatable {
    case left
    /// `x` is the middle of the text: every line is centred on it.
    case center
  }

  let font: GlyphFont

  init(font: GlyphFont = StrokeFont.standard) { self.font = font }

  /// The pen paths. `(x, y)` is the top left of the first line, or its top middle when centred.
  func polylines(text: String, x: Double, y: Double, size: Double, maxWidth: Double, align: Alignment = .left) -> [[Vec2]] {
    let scale = size / font.lineHeight
    var out: [[Vec2]] = []
    for (index, line) in wrap(text, width: maxWidth, scale: scale).enumerated() {
      if index >= TextLayout.maximumLines { break }
      var pen = align == .center ? x - width(of: line, scale: scale) / 2 : x
      let top = y + Double(index) * size
      for scalar in line {
        let glyph = font.glyph(for: scalar)
        for stroke in glyph.strokes {
          out.append(stroke.map { Vec2(pen + $0.x * scale, top + ($0.y - font.lineTop) * scale) })
        }
        pen += glyph.advance * scale
      }
    }
    return out
  }

  func width(of line: [Unicode.Scalar], scale: Double) -> Double {
    line.reduce(0) { $0 + font.glyph(for: $1).advance * scale }
  }

  /// The biggest size, at most `size`, at which the text wrapped to `box`'s width fits its height (down to `minimum`), and the lines it makes.
  func fitting(_ text: String, in box: Vec2, size: Double, minimum: Double) -> (size: Double, lines: [[Unicode.Scalar]]) {
    var current = size
    while true {
      let lines = wrap(text, width: box.x, scale: current / font.lineHeight)
      if Double(lines.count) * current <= box.y || current <= minimum { return (max(current, minimum), lines) }
      current = max(current * 0.92, minimum)
    }
  }

  /// The lines, as characters.
  func wrap(_ text: String, width: Double, scale: Double) -> [[Unicode.Scalar]] {
    let chars = TextNormalizer.characters(of: text, font: font)
    func advance(_ s: Unicode.Scalar) -> Double { font.glyph(for: s).advance * scale }
    var lines: [[Unicode.Scalar]] = []
    for paragraph in chars.split(separator: "\n", omittingEmptySubsequences: false) {
      var line: [Unicode.Scalar] = []
      var lineWidth = 0.0
      var words = paragraph.split(separator: " ", omittingEmptySubsequences: true).map { Array($0) }
      if words.isEmpty { lines.append([]); continue }
      var i = 0
      while i < words.count {
        let word = words[i]
        let wordWidth = word.reduce(0) { $0 + advance($1) }
        let gap = line.isEmpty ? 0 : advance(" ")
        if !line.isEmpty, lineWidth + gap + wordWidth > width {
          lines.append(line)
          line = []
          lineWidth = 0
          continue
        }
        if line.isEmpty, wordWidth > width, word.count > 1 {
          var fit = 0
          var taken = 0.0
          while fit < word.count - 1, taken + advance(word[fit]) <= width { taken += advance(word[fit]); fit += 1 }
          fit = max(fit, 1)
          line = Array(word[..<fit])
          lines.append(line)
          line = []
          words[i] = Array(word[fit...])
          continue
        }
        if !line.isEmpty { line.append(" "); lineWidth += gap }
        line.append(contentsOf: word)
        lineWidth += wordWidth
        i += 1
      }
      lines.append(line)
    }
    return lines
  }
}
