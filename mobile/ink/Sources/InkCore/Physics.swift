import Foundation
import simd

/// The small closed-form pieces the movement controller is made of. Each is a pure function of
/// elapsed time, so a dropped frame changes nothing but where the sample lands: motion is the
/// same at 60 and 120 Hz.
public enum RubberBand {
  /// iOS's rubber band: the displayed distance for a finger distance `x` past an edge, never
  /// more than `limit` (the viewport's extent on that axis). The constant is UIScrollView's.
  public static let stiffness = 0.55

  public static func displayed(_ x: Double, limit: Double) -> Double {
    guard limit > 0 else { return 0 }
    let magnitude = abs(x)
    let d = (1 - 1 / (magnitude * stiffness / limit + 1)) * limit
    return x < 0 ? -d : d
  }

  /// The finger distance that displays as `y` (the inverse), used to re-anchor a gesture that
  /// starts while the camera is already past an edge.
  public static func finger(forDisplayed y: Double, limit: Double) -> Double {
    guard limit > 0 else { return 0 }
    let magnitude = min(abs(y), limit * 0.999)
    let x = limit * (1 / (1 - magnitude / limit) - 1) / stiffness
    return y < 0 ? -x : x
  }
}

/// Momentum: exponential velocity decay with iOS's `UIScrollView.DecelerationRate.normal`
/// (0.998 per millisecond).
public enum Decay {
  public static let ratePerMillisecond = 0.998
  /// -ln(rate per second): the decay constant k, v(t) = v0 * e^(-k t).
  public static let k: Double = -log(ratePerMillisecond) * 1000

  /// Position change and new velocity after `dt` seconds of free deceleration from `v`.
  public static func advance(velocity v: Double, dt: Double) -> (delta: Double, velocity: Double) {
    let e = exp(-k * dt)
    return (v * (1 - e) / k, v * e)
  }

  /// Where a flick with velocity `v` ends if nothing stops it.
  public static func travel(velocity v: Double) -> Double { v / k }
}

/// A critically damped spring toward a target: the bounce-back, the zoom bounce and the
/// "glide to the new page" animation. No oscillation, closed form, exact for any `dt`.
public enum Spring {
  /// Natural frequency, rad/s. 14 settles in about 0.4 s: firm, no wobble.
  public static let omega = 14.0

  /// `x` is the offset from the target (so the target is 0); returns the new offset and velocity.
  public static func advance(offset x: Double, velocity v: Double, dt: Double, omega w: Double = Spring.omega) -> (offset: Double, velocity: Double) {
    let e = exp(-w * dt)
    let c = v + w * x
    return ((x + c * dt) * e, (v - w * c * dt) * e)
  }
}

/// Finger velocity from recent samples. Looks at the last 100 ms only: a finger that rested
/// before lifting has no velocity.
public struct VelocityTracker {
  public static let window = 0.1
  public static let restingAfter = 0.08
  /// Slower than this at lift-off is not a flick.
  public static let minimumSpeed = 60.0
  public static let maximumSpeed = 9000.0

  private var samples: [(t: TimeInterval, p: Vec2)] = []

  public init() {}

  public mutating func reset() { samples.removeAll(keepingCapacity: true) }

  public mutating func add(_ p: Vec2, at t: TimeInterval) {
    samples.append((t, p))
    samples.removeAll { t - $0.t > Self.window }
  }

  /// Points per second at lift-off time `t`.
  public func velocity(at t: TimeInterval) -> Vec2 {
    guard let first = samples.first, let last = samples.last, last.t > first.t else { return .zero }
    if t - last.t > Self.restingAfter { return .zero }
    var v = (last.p - first.p) / (last.t - first.t)
    let speed = simd_length(v)
    if speed < Self.minimumSpeed { return .zero }
    if speed > Self.maximumSpeed { v *= Self.maximumSpeed / speed }
    return v
  }
}

extension RubberBand {
  /// Pulls `raw` back inside `range` the way the finger-to-screen mapping does: inside, 1:1;
  /// past an edge, the iOS rubber band. `scale` converts the axis' units to screen points
  /// (zoom for a position axis, 1 for log-zoom) and `limit` is the most the band shows, in points.
  public static func apply(_ raw: Double, in range: Interval, scale: Double, limit: Double) -> Double {
    let over = range.overshoot(raw)
    if over == 0 { return raw }
    let bound = over < 0 ? range.lower : range.upper
    return bound + displayed(over * scale, limit: limit) / scale
  }

  /// The raw (finger) value that `apply` shows as `shown`.
  public static func remove(_ shown: Double, in range: Interval, scale: Double, limit: Double) -> Double {
    let over = range.overshoot(shown)
    if over == 0 { return shown }
    let bound = over < 0 ? range.lower : range.upper
    return bound + finger(forDisplayed: over * scale, limit: limit) / scale
  }
}
