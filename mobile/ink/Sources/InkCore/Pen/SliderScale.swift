import Foundation

/// How a slider's position (0...1) maps to a setting, and back. The pen's thickness spans 0.4...16 units but nearly all
/// writing is 1-3, so a linear slider gave that part of the range 12 % of its travel; a logarithmic one gives it 30 %
/// (position 0.25 is 1.0 unit, 0.55 is 3.0 units), and a step of the same length changes a thin line by the same
/// proportion as a thick one. The eraser's size uses the same scale.
public struct SliderScale: Equatable {
  public enum Curve: Equatable {
    case linear
    /// value = lower x (upper / lower)^position: equal steps are equal ratios.
    case logarithmic
  }

  public let lower: Double
  public let upper: Double
  public let curve: Curve

  public init(lower: Double, upper: Double, curve: Curve) {
    precondition(lower > 0 && upper > lower, "a slider scale needs 0 < lower < upper")
    self.lower = lower
    self.upper = upper
    self.curve = curve
  }

  public static func logarithmic(_ range: ClosedRange<Double>) -> SliderScale { SliderScale(lower: range.lowerBound, upper: range.upperBound, curve: .logarithmic) }
  public static func linear(_ range: ClosedRange<Double>) -> SliderScale { SliderScale(lower: range.lowerBound, upper: range.upperBound, curve: .linear) }

  /// The setting at slider position `position` (clamped into 0...1).
  public func value(at position: Double) -> Double {
    let p = min(max(position.isFinite ? position : 0, 0), 1)
    switch curve {
    case .linear: return lower + (upper - lower) * p
    case .logarithmic: return lower * pow(upper / lower, p)
    }
  }

  /// The slider position of a setting (clamped into the range).
  public func position(of value: Double) -> Double {
    let v = min(max(value.isFinite ? value : lower, lower), upper)
    switch curve {
    case .linear: return (v - lower) / (upper - lower)
    case .logarithmic: return log(v / lower) / log(upper / lower)
    }
  }
}
