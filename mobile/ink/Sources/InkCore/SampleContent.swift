import Foundation

/// A small deterministic random generator (SplitMix64): the same seed gives the same numbers on
/// every platform and Swift version, which `SystemRandomNumberGenerator` and `Double.random` do not
/// promise. Sample content must be reproducible so tests and screenshots compare like with like.
public struct SplitMix64: RandomNumberGenerator {
  private var state: UInt64

  public init(seed: UInt64) { state = seed }

  public mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }

  /// A number in [0, 1).
  public mutating func unit() -> Double { Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0) }

  public mutating func uniform(_ lo: Double, _ hi: Double) -> Double { lo + (hi - lo) * unit() }
}

/// Handwriting-like strokes for testing the engine before the pen exists (step 3): rows of
/// cursive-looking loops with a pressure-like radius, laid out to fill an area with `count`
/// strokes. Every stroke is a smooth chain of about nine quadratic segments, the size of a
/// letter group. Deterministic in the seed.
public struct HandwritingGenerator {
  public var seed: UInt64
  public var palette: [InkColor]

  public static let defaultPalette = [InkColor(hex: 0xF3F3F3), InkColor(hex: 0xF7B382), InkColor(hex: 0x65B4F1), InkColor(hex: 0xFC7E9C)]
  /// Points per stroke: n points make n - 2 segments.
  public static let pointsPerStroke = 11

  public init(seed: UInt64, palette: [InkColor] = HandwritingGenerator.defaultPalette) {
    self.seed = seed
    self.palette = palette
  }

  /// `count` strokes filling `area` (page units), ids from `makeID`.
  public func strokes(count: Int, in area: Rect, makeID: () -> StrokeID) -> [Stroke] {
    guard count > 0, area.width > 0, area.height > 0 else { return [] }
    var rng = SplitMix64(seed: seed)
    // Rows of cells, a cell about twice as wide as it is tall, one stroke per cell.
    let cellHeight = min(max((area.width * area.height / (2 * Double(count))).squareRoot(), 3), 40)
    let rows = max(Int((area.height / cellHeight).rounded(.down)), 1)
    let columns = (count + rows - 1) / rows
    let cellW = area.width / Double(columns)
    let cellH = area.height / Double(rows)
    let baseRadius = min(max(cellH * 0.06, 0.25), 0.9)

    var out: [Stroke] = []
    out.reserveCapacity(count)
    for i in 0..<count {
      let column = i % columns, row = i / columns
      let x0 = area.minX + Double(column) * cellW + rng.uniform(0, cellW * 0.1)
      let baseline = area.minY + Double(row) * cellH + cellH * 0.78 + rng.uniform(-cellH * 0.04, cellH * 0.04)
      let loopWidth = cellH * 0.28 * rng.uniform(0.8, 1.2)
      let loopHeight = cellH * 0.7 * rng.uniform(0.7, 1.2)
      let phase = rng.uniform(0, 2 * Double.pi)
      let advance = cellW * 0.85
      let n = Self.pointsPerStroke
      var points: [StrokeNode] = []
      points.reserveCapacity(n)
      for k in 0..<n {
        let f = Double(k) / Double(n - 1)
        let theta = f * 4 * Double.pi
        let x = x0 + advance * f + loopWidth * sin(theta)
        let y = baseline - loopHeight * (1 - cos(theta)) / 2 * (1 + 0.35 * sin(theta * 0.5 + phase))
        let pressure = 0.6 + 0.4 * sin(Double.pi * f)
        points.append(StrokeNode(Vec2(x, y), radius: max(baseRadius * (0.75 + 0.5 * pressure), 0.2)))
      }
      let colour = rng.unit() < 0.8 || palette.count < 2 ? palette[0] : palette[1 + Int(rng.next() % UInt64(palette.count - 1))]
      out.append(Stroke(id: makeID(), color: colour, nodes: StrokeChain.smooth(points)))
    }
    return out
  }
}

/// A page of lines of known width at known places, and a ruler, so "one with the page" and
/// "width on the page" can be checked by eye and by pixel tests at any zoom. Everything is white
/// ink in page units; the numbers below are the contract the UI tests copy.
public enum CalibrationContent {
  public static let ink = InkColor(hex: 0xFFFFFF)

  /// Horizontal bars: centre line y, width, from x to x (centre line of the round-capped stroke).
  public static let horizontalBars: [(y: Double, width: Double, from: Double, to: Double)] = [
    (60, 1, 80, 520), (90, 2, 80, 520), (120, 4, 80, 520), (150, 8, 80, 520),
  ]
  /// Vertical bars: centre line x, width, from y to y.
  public static let verticalBars: [(x: Double, width: Double, from: Double, to: Double)] = [
    (100, 1, 190, 290), (140, 2, 190, 290), (180, 4, 190, 290), (220, 8, 190, 290),
  ]
  /// The ruler: a baseline at y = 310 from x = 40 to 560, a tick every 10 units (6 long, 12 every 50th).
  public static let rulerY = 310.0
  public static let rulerFrom = 40.0
  public static let rulerTo = 560.0
  public static let rulerTickWidth = 0.6
  public static let rulerBaselineWidth = 0.6
  /// Nothing the calibration draws is below this y: handwriting may start under it.
  public static let bottom = 320.0

  public static func strokes(makeID: () -> StrokeID) -> [Stroke] {
    var out: [Stroke] = []
    func add(_ nodes: [StrokeNode]) { out.append(Stroke(id: makeID(), color: ink, nodes: nodes)) }
    func node(_ x: Double, _ y: Double, _ width: Double) -> StrokeNode { StrokeNode(Vec2(x, y), radius: width / 2) }

    for b in horizontalBars { add(StrokeChain.line(from: node(b.from, b.y, b.width), to: node(b.to, b.y, b.width))) }
    for b in verticalBars { add(StrokeChain.line(from: node(b.x, b.from, b.width), to: node(b.x, b.to, b.width))) }
    add(StrokeChain.line(from: node(rulerFrom, rulerY, rulerBaselineWidth), to: node(rulerTo, rulerY, rulerBaselineWidth)))
    var x = rulerFrom
    var tick = 0
    while x <= rulerTo + 1e-9 {
      let length = tick % 5 == 0 ? 12.0 : 6.0
      add(StrokeChain.line(from: node(x, rulerY, rulerTickWidth), to: node(x, rulerY - length, rulerTickWidth)))
      x += 10
      tick += 1
    }
    return out
  }
}

/// Puts sample content onto pages through the store (the debug menu and the launch flags use it).
public enum SampleContent {
  /// Replaces the page's strokes with `count` handwriting strokes, below `reservingTop` page units.
  public static func fillWithHandwriting(page: Page, count: Int, seed: UInt64, store: StrokeStore, reservingTop: Double = 0) {
    store.removeAll(on: page.id)
    let margin = 30.0
    let area = Rect(x: margin, y: margin + reservingTop, width: page.size.x - 2 * margin, height: page.size.y - 2 * margin - reservingTop)
    let strokes = HandwritingGenerator(seed: seed).strokes(count: count, in: area) { store.makeStrokeID() }
    store.append(contentsOf: strokes, to: page.id)
  }

  /// Adds the calibration pattern to the page (on top of whatever it has).
  public static func addCalibration(to page: Page, store: StrokeStore) {
    store.append(contentsOf: CalibrationContent.strokes { store.makeStrokeID() }, to: page.id)
  }
}
