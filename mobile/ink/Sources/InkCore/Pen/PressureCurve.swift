import Foundation

/// What a pressure curve may look at, per sample.
public struct PressureInput: Equatable {
  /// Force, 0...1 of the device's maximum; the curve's input when `hasForce`.
  public var force: Double
  public var hasForce: Bool
  /// How fast the pen moves, page units per second (smoothed). The only "pressure" a finger has.
  public var speed: Double
  public var altitude: Double

  public init(force: Double, hasForce: Bool, speed: Double = 0, altitude: Double = .pi / 2) {
    self.force = force
    self.hasForce = hasForce
    self.speed = speed
    self.altitude = altitude
  }
}

/// How hard the pen presses becomes how wide the line is: a factor on the nib's base width, 1 being
/// "the thickness the user chose". A strategy, so a nib can bring its own curve, and composable: the
/// decorators below wrap any curve.
public protocol PressureCurve {
  func widthFactor(_ input: PressureInput) -> Double
}

/// The base response to force (what sets "pressure sensitivity").
///
/// Force is first normalised against `firmForce` (writing rarely exceeds a third of the Pencil's range, so
/// the curve spends its range where the hand is), eased with a power below 1 (light touches count a bit
/// more), and then mapped through an exponential: the width factor is 2^(sensitivity * e(x)), where the
/// exponent e is a smooth quadratic through three fixed points:
///
///   e(0) = -0.96        so no force gives 2^-0.96 = 0.51x at sensitivity 1
///   e(neutral) = 0      so the thickness slider is the width of a normal stroke (neutral = 0.4)
///   e(1) = log2(3.4)    so firm force gives 3.4x at sensitivity 1 (it was 2.7x with a straight exponent)
///
///   sensitivity 0   constant width: the factor is 1 whatever the force
///   sensitivity 1   0.51 ... 3.4
///   sensitivity 0.5 0.71 ... 1.84
///
/// The quadratic is a x + b x^2 (x measured from neutral): a is 2.62 and b 0.54, so the slope never
/// reverses (it is 2.2 at no force and 3.4 at firm force) and the curve is smooth and monotonic. It is
/// ratio-symmetric locally (the same force step multiplies the width by the same amount at every thickness).
/// Without force (a finger, a mouse) the base curve is 1: `SpeedThinningCurve` gives those a response.
public struct ForceResponseCurve: PressureCurve {
  public var sensitivity: Double
  public static let firmForce = 0.55
  public static let easing = 0.8
  public static let neutral = 0.4
  /// The width factor at sensitivity 1 with no force and with firm force (the curve's two ends).
  public static let lightFactor = pow(2, -0.96)
  public static let firmFactor = 3.4

  private static let lowExponent = log2(lightFactor)
  private static let highExponent = log2(firmFactor)
  /// e(x) = linear * (x - neutral) + quadratic * (x - neutral)^2 through the three points above.
  private static let quadratic: Double = {
    let lo = neutral, hi = 1 - neutral
    return (highExponent / hi - lowExponent / -lo) / (hi + lo)
  }()
  private static let linear = highExponent / (1 - neutral) - quadratic * (1 - neutral)

  public init(sensitivity: Double) { self.sensitivity = min(max(sensitivity, 0), 1) }

  public func widthFactor(_ input: PressureInput) -> Double {
    guard input.hasForce else { return 1 }
    let x = pow(min(max(input.force / Self.firmForce, 0), 1), Self.easing) - Self.neutral
    return pow(2, sensitivity * (Self.linear * x + Self.quadratic * x * x))
  }
}

/// Decorator: keeps the factor in `lower...upper` (so no sensitivity can make a line vanish or a blob).
public struct ClampedPressureCurve: PressureCurve {
  public let base: PressureCurve
  public let lower: Double
  public let upper: Double

  public init(_ base: PressureCurve, lower: Double = 0.3, upper: Double = 4) {
    self.base = base
    self.lower = lower
    self.upper = upper
  }

  public func widthFactor(_ input: PressureInput) -> Double { min(max(base.widthFactor(input), lower), upper) }
}

/// Decorator: for input with no force, a fast stroke is thinner, the way a pen skates over paper. The
/// factor falls smoothly from 1 at rest to `1 - 0.45 * strength` at `referenceSpeed` and beyond. Input with
/// force passes through unchanged. `strength` is the pressure sensitivity: 0 keeps a finger's line constant.
public struct SpeedThinningCurve: PressureCurve {
  public let base: PressureCurve
  public let strength: Double
  public let referenceSpeed: Double
  public static let maximumThinning = 0.45

  public init(_ base: PressureCurve, strength: Double, referenceSpeed: Double = 900) {
    self.base = base
    self.strength = min(max(strength, 0), 1)
    self.referenceSpeed = referenceSpeed
  }

  public func widthFactor(_ input: PressureInput) -> Double {
    let factor = base.widthFactor(input)
    guard !input.hasForce, referenceSpeed > 0 else { return factor }
    let t = min(max(input.speed / referenceSpeed, 0), 1)
    let eased = t * t * (3 - 2 * t)
    return factor * (1 - Self.maximumThinning * strength * eased)
  }
}

/// Factory: the curve a configuration asks for. One place decides how the pieces stack.
public enum PressureCurveFactory {
  public static func make(sensitivity: Double) -> PressureCurve {
    ClampedPressureCurve(SpeedThinningCurve(ForceResponseCurve(sensitivity: sensitivity), strength: sensitivity))
  }
}

/// How the ends of a stroke taper. `sharpness` 0 is a round blunt end (no taper at all); 1 is a fine point.
///
/// Both ends taper over `length` page units of the stroke measured along it, from `tip` times the full
/// radius at the very end, easing (smoothstep) to the full radius:
///   length = 2.5 * thickness * sharpness      (0 when blunt, 2.5 widths when sharp)
///   tip    = 1 - 0.92 * sharpness             (1 when blunt, 0.08 when sharp)
/// A stroke shorter than two tapers is thin throughout, which is what a quick flick of a fine pen does.
public struct TipTaper: Equatable {
  public var sharpness: Double
  public var thickness: Double
  public static let lengthInWidths = 2.5
  public static let tipDrop = 0.92

  public init(sharpness: Double, thickness: Double) {
    self.sharpness = min(max(sharpness, 0), 1)
    self.thickness = thickness
  }

  public var length: Double { Self.lengthInWidths * thickness * sharpness }
  public var tip: Double { 1 - Self.tipDrop * sharpness }

  /// The radius factor at `distance` page units from an end of the stroke.
  public func factor(atDistanceFromEnd distance: Double) -> Double {
    let l = length
    guard l > 0 else { return 1 }
    let u = min(max(distance / l, 0), 1)
    let eased = u * u * (3 - 2 * u)
    return tip + (1 - tip) * eased
  }
}
