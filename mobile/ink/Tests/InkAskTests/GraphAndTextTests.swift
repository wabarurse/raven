import XCTest
import InkCore
@testable import InkAsk

final class GraphAndTextTests: XCTestCase {
  private func plot(_ fn: String, x: ClosedRange<Double>, y: ClosedRange<Double>, axes: Bool = true) throws -> GraphGeometry {
    let frame = Rect(x: 100, y: 100, width: 300, height: 200)
    return GraphPlotter.plot(GraphSpec(frame: frame, xRange: x, yRange: y, functions: [fn], axes: axes), expressions: [try MathExpression(fn)])
  }

  // MARK: Graphs

  func testAsymptotesDrawNoVerticalJoin() throws {
    for (fn, x, y) in [("tan(x)", -7.0...7, -5.0...5), ("1/x", -5.0...5, -5.0...5), ("1/(x-1)", -5.0...5, -4.0...4), ("tan(x)+1/x", -3.0...3, -3.0...3)] {
      let g = try plot(fn, x: x, y: y)
      XCTAssertGreaterThanOrEqual(g.curves.count, 2, "\(fn): cut at the asymptotes")
      for curve in g.curves {
        for (a, b) in zip(curve, curve.dropFirst()) {
          XCTAssertLessThan(abs(b.y - a.y), 120, "\(fn): a join of \(abs(b.y - a.y)) units high from \(a) to \(b)")
        }
      }
    }
  }

  func testCurvesStayInTheFrameAndFollowTheFunction() throws {
    let g = try plot("x^2", x: -3...3, y: -1...5)
    let frame = Rect(x: 100, y: 100, width: 300, height: 200)
    XCTAssertEqual(g.curves.count, 1)
    for p in g.curves[0] { XCTAssertTrue(frame.insetBy(dx: -1e-6, dy: -1e-6).contains(p)) }
    let atZero = g.curves[0].min { abs($0.x - 250) < abs($1.x - 250) }!
    XCTAssertEqual(atZero.y, 300 - (0 - -1) / 6 * 200, accuracy: 0.5, "x^2 at 0 is on y = 0")
    let clipped = try plot("3sin(x)", x: 0...6.3, y: -1...1)
    XCTAssertGreaterThanOrEqual(clipped.curves.count, 3, "the wave leaves the frame above and below: pieces")
    XCTAssertTrue(clipped.curves.allSatisfy { $0.allSatisfy { $0.y >= 100 - 1e-6 && $0.y <= 300 + 1e-6 } })
  }

  func testGapsWhereThereIsNoValue() throws {
    let g = try plot("sqrt(x)", x: -4...4, y: -1...3)
    XCTAssertEqual(g.curves.count, 1)
    XCTAssertGreaterThanOrEqual(g.curves[0].first!.x, 250 - 1, "nothing left of 0")
    XCTAssertTrue(try plot("ln(x)", x: -4...4, y: -3...3).curves.allSatisfy { $0.first!.x > 250 })
    XCTAssertTrue(try plot("1/0*x", x: -4...4, y: -3...3).curves.isEmpty)
  }

  func testAxesCrossAtZeroWhenInRangeElseStayAtTheEdgeAndCarryTicks() throws {
    let g = try plot("x", x: -2...4, y: -1...3)
    XCTAssertEqual(g.axes[0], [Vec2(100, 300 - 1.0 / 4 * 200), Vec2(400, 300 - 1.0 / 4 * 200)])
    XCTAssertEqual(g.axes[1][0].x, 100 + 2.0 / 6 * 300, accuracy: 1e-9)
    XCTAssertGreaterThan(g.axes.count, 2 + 4, "ticks on both axes")
    let off = try plot("x", x: 2...6, y: 5...9)
    XCTAssertEqual(off.axes[0][0].y, 300, "the x axis sits at the bottom when 0 is below the range")
    XCTAssertEqual(off.axes[1][0].x, 100)
    XCTAssertTrue(try plot("x", x: 0...1, y: 0...1, axes: false).axes.isEmpty)
    let cases: [(ClosedRange<Double>, [Double])] = [(0...10, [0, 2, 4, 6, 8, 10]), (-1...1, [-1, -0.5, 0, 0.5, 1]), (0...1e-9, [0, 2e-10, 4e-10, 6e-10, 8e-10, 1e-9]), (3...3.0001, [3, 3.00002, 3.00004, 3.00006, 3.00008, 3.0001])]
    for (range, expected) in cases {
      let ticks = GraphPlotter.ticks(in: range)
      XCTAssertEqual(ticks.count, expected.count, "\(range)")
      for (t, e) in zip(ticks, expected) { XCTAssertEqual(t, e, accuracy: (range.upperBound - range.lowerBound) * 1e-9) }
    }
  }

  // MARK: The font

  func testTheFontCoversWhatTheBriefNames() {
    let font = StrokeFont.standard
    let wanted = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 !\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"
      + "αβγδεζηθικλμνξοπρστυφχψωΑΒΓΔΕΖΗΘΙΚΛΜΝΞΟΠΡΣΤΥΦΧΨΩ"
      + "±×÷≤≥≠≈∞√∫∑π θ→°²³¹⁰⁴⁵⁶⁷⁸⁹⁺⁻ⁿ₀₁₂₃₄₅₆₇₈₉∂∇∏∈∩∪⊂⊃∝≡←↑↓∓·∴∠⊥∃⇒−′€£½¼¾éüñ“”–—"
    for scalar in wanted.unicodeScalars where scalar != " " {
      XCTAssertNotNil(font.glyph(scalar.value), "no glyph for \(scalar) U+\(String(scalar.value, radix: 16))")
      XCTAssertFalse(font.glyph(scalar.value)?.strokes.isEmpty ?? true, "\(scalar) draws nothing")
    }
    XCTAssertEqual(font.glyph(for: "ž"), font.glyph(for: "z"), "an accent it has no glyph for falls back to the letter")
    XCTAssertEqual(font.glyph(for: "🙂"), font.glyph(for: "?"))
    XCTAssertEqual(TextNormalizer.characters(of: "“a”—b…\u{2019}\u{00A0}x", font: font).map(Character.init), Array("“a”—b...' x"), "its own glyphs stay, lookalikes it lacks become plain")
    XCTAssertEqual(TextNormalizer.characters(of: "a\tb\u{7}\r\n", font: font).map(Character.init), Array("a  b\n"))
  }

  func testEveryGlyphStaysInsideItsLineBoxAndHasAnAdvance() {
    let font = StrokeFont.standard
    for code in font.scalars {
      guard let g = font.glyph(code) else { continue }
      let accented = (0xC0...0xFF).contains(code) || code == 0x178
      XCTAssertGreaterThan(g.advance, 0, "U+\(String(code, radix: 16))")
      for p in g.strokes.flatMap({ $0 }) {
        XCTAssertTrue(p.y >= font.lineTop - (accented ? 300 : 120) && p.y <= font.lineTop + font.lineHeight + 60, "U+\(String(code, radix: 16)) y \(p.y)")
      }
    }
  }

  // MARK: Layout

  func testLayoutWrapsBreaksLinesAndKeepsInsideTheWidth() {
    let layout = TextLayout()
    let size = 20.0, scale = size / StrokeFont.standard.lineHeight
    let tests: [(String, Double)] = [("hello", 1000), ("hello world and more", 1000), ("hello\nworld", 1000), ("a\n\nb", 1000), ("one two three four five six seven", 90), ("a b c d e f g h", 20)]
    for (text, width) in tests {
      let lines = layout.wrap(layout.letters(text), width: width / scale)
      for line in lines {
        let w = line.reduce(0) { $0 + $1.glyph.advance * scale }
        XCTAssertLessThanOrEqual(w, width + 1e-9, "'\(text)': a line \(w) wide in \(width)")
      }
    }
    XCTAssertEqual(layout.wrap(layout.letters("hello\nworld"), width: 1000 / scale).count, 2)
    XCTAssertEqual(layout.wrap(layout.letters("a\n\nb"), width: 1000 / scale).count, 3)
    XCTAssertGreaterThan(layout.wrap(layout.letters("one two three four five six seven"), width: 90 / scale).count, 2)
    let longWord = layout.wrap(layout.letters(String(repeating: "W", count: 40)), width: 100 / scale)
    XCTAssertGreaterThan(longWord.count, 3, "a word wider than the line is broken")
    XCTAssertEqual(longWord.flatMap { $0 }.count, 40, "and loses nothing")
    XCTAssertEqual(layout.wrap(layout.letters("W"), width: 1 / scale).count, 1, "a line narrower than a letter still moves on")
    let paths = layout.polylines(text: "Hi\nyo", x: 50, y: 60, size: 20, maxWidth: 500)
    for p in paths.flatMap({ $0 }) {
      XCTAssertTrue(p.x >= 49, "\(p)")
      XCTAssertTrue(p.y >= 57 && p.y <= 103, "\(p)")
    }
  }

  func testASignTheFontLacksIsNeverAnEmptyBox() {
    let font = StrokeFont.standard
    let cases: [(name: String, text: String, drawn: String)] = [
      ("a circle is a small o", "a ○ b", "a o b"), ("a dotted bar is a bar", "x ┆ y", "x | y"), ("box-drawing lines", "a─b│c", "a-b|c"), ("an emoji is left out", "go 🙂!", "go !"),
      ("a shape with no close match is left out", "a ⌘ b", "a  b"), ("a letter of a script it lacks stays (the font draws its ?)", "日", "日"), ("what it has is kept", "a ≤ b → c", "a ≤ b → c"),
      ("what the font has is kept, curly quotes too", "\u{201C}hi\u{201D}", "\u{201C}hi\u{201D}"), ("a lookalike it lacks is plain", "\u{2033}x\u{2033}", "\"x\""), ("a tab is two spaces", "a\tb", "a  b"),
    ]
    for item in cases {
      XCTAssertEqual(String(String.UnicodeScalarView(TextNormalizer.characters(of: item.text, font: font))), item.drawn, item.name)
    }
  }
}
