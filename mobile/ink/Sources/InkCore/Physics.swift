import Foundation
import simd

/// Every constant that decides how the page feels when it moves after, or against, the fingers.
/// One place, so the next round of feedback is a change of a number here. Durations are for the
/// critically damped spring `x(t) = x0 (1 + w t) e^(-w t)` from rest, to within 0.5 pt (one device
/// pixel at 2x) of its target; the controller then snaps the last 0.1 pt.
///
///                         step 1 (d18a6ded)        round 2 (now)
///   rubber band           slope 0.55, travel       slope 0.40, travel at most 0.30 of the
///                         up to the whole          viewport (min 240 pt): 100 pt of finger
///                         viewport: 100 pt of      shows 36 pt (was 52), 300 shows 90 (was
///                         finger showed 52 pt,     145), 600 shows 144 (was 258), never more
///                         300 showed 145           than 358 pt on an 1194 pt axis
///   zoom band             slope 0.55, up to 3x     slope 0.40, up to 1.6x past a limit
///   spring-back, snap     w = 14: 0.53 s from      w = 30: 0.25 s from 100 pt, 0.29 s from
///   to the middle, zoom   100 pt (measured 0.76-   300 pt (to 0.5 pt); the last 0.1 pt snaps
///   bounce                0.80 s, the tail and a   at 0.31 s / 0.35 s
///                         0.05 pt snap)
///   glide to a new page   w = 14                   w = 26: 0.39 s over 1000 pt (to 0.5 pt)
///   pull to add a page    threshold 100 pt shown,  200 pt of finger (65 pt shown on an 1194 pt
///                         198 pt of finger, held   axis, 61 on an iPhone's 874), held 120 ms
///                         120 ms
///   momentum              0.998 per ms             unchanged (the owner: movement feels good)
public enum MovementTuning {
  /// Finger distance to shown distance near an edge (small distances): the shown distance is
  /// about this fraction of the finger's. UIScrollView's is 0.55.
  public static let rubberBandStiffness = 0.40
  /// The most the band can show, as a fraction of the viewport's extent on that axis...
  public static let rubberBandTravelFraction = 0.30
  /// ...but never less than this many points, so a pull to add a page stays reachable on a short screen.
  public static let rubberBandMinimumTravel = 240.0
  /// The same for log-zoom past the minimum or maximum, and the farthest it shows (a factor).
  public static let zoomBandStiffness = 0.40
  public static let zoomBandMaxFactor = 1.6
  /// Natural frequency (rad/s) of the spring-back, the snap to the middle and the zoom bounce.
  public static let springOmega = 30.0
  /// ...and of the glide to a page that was just added (it travels farther).
  public static let glideOmega = 26.0
  /// A spring this close (points) to its target, and slower than `restSpeed`, lands on it.
  public static let restDistance = 0.1
  public static let restSpeed = 10.0
  /// Momentum: velocity decays by this factor per millisecond (iOS's `.normal`).
  public static let decayPerMillisecond = 0.998
  /// A release adds a page when the finger has pulled the bottom this many points past the end
  /// (finger travel past the edge, before the band): measured in finger distance, so how hard the
  /// pull is stays the same when the band's constants change. 200 pt is step 1's comfortable pull
  /// (step 1 armed at 198 pt of finger); on the iPad Pro 11 portrait the page then shows 65 pt
  /// past the end (`pullThreshold(viewportHeight:)`).
  public static let pullFingerDistance = 200.0
  /// ...and has stayed there this long (seconds).
  public static let pullDwell = 0.12

  /// The most the position band shows on an axis of `extent` points.
  public static func bandTravel(extent: Double) -> Double { max(extent * rubberBandTravelFraction, rubberBandMinimumTravel) }

  /// How far past the end (screen points, as shown) the bottom is when the finger has pulled
  /// `pullFingerDistance`, on a viewport `height` points tall.
  public static func pullThreshold(viewportHeight height: Double) -> Double {
    RubberBand.displayed(pullFingerDistance, limit: bandTravel(extent: height))
  }
}

/// The small closed-form pieces the movement controller is made of. Each is a pure function of
/// elapsed time, so a dropped frame changes nothing but where the sample lands: motion is the
/// same at 60 and 120 Hz.
public enum RubberBand {
  public static let stiffness = MovementTuning.rubberBandStiffness

  /// The displayed distance for a finger distance `x` past an edge, never more than `limit` (the
  /// most the band shows): iOS's curve, `(1 - 1 / (x * stiffness / limit + 1)) * limit`.
  public static func displayed(_ x: Double, limit: Double, stiffness: Double = RubberBand.stiffness) -> Double {
    guard limit > 0 else { return 0 }
    let magnitude = abs(x)
    let d = (1 - 1 / (magnitude * stiffness / limit + 1)) * limit
    return x < 0 ? -d : d
  }

  /// The finger distance that displays as `y` (the inverse), used to re-anchor a gesture that
  /// starts while the camera is already past an edge.
  public static func finger(forDisplayed y: Double, limit: Double, stiffness: Double = RubberBand.stiffness) -> Double {
    guard limit > 0 else { return 0 }
    let magnitude = min(abs(y), limit * 0.999)
    let x = limit * (1 / (1 - magnitude / limit) - 1) / stiffness
    return y < 0 ? -x : x
  }
}

/// Momentum: exponential velocity decay with iOS's `UIScrollView.DecelerationRate.normal`
/// (0.998 per millisecond).
public enum Decay {
  public static let ratePerMillisecond = MovementTuning.decayPerMillisecond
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
  /// Natural frequency, rad/s (`MovementTuning.springOmega`): 30 settles in about 0.28 s, no wobble.
  public static let omega = MovementTuning.springOmega

  /// `x` is the offset from the target (so the target is 0); returns the new offset and velocity.
  public static func advance(offset x: Double, velocity v: Double, dt: Double, omega w: Double = Spring.omega) -> (offset: Double, velocity: Double) {
    let e = exp(-w * dt)
    let c = v + w * x
    return ((x + c * dt) * e, (v - w * c * dt) * e)
  }
}

/// Finger velocity from recent samples: a weighted least-squares line through position against
/// time, over the last `window` seconds, with weights that fall off exponentially with age
/// (`tau`), so the newest 50-80 ms decide. A plain first-to-last average under-reads an
/// accelerating flick (the finger is fastest at lift-off) and is thrown by one noisy sample; the
/// fit uses every sample and still follows the end of the gesture. A finger that rested before
/// lifting has no velocity.
public struct VelocityTracker {
  /// Samples older than this (seconds, before the newest) are dropped.
  public static let window = 0.1
  /// Weight of a sample of age `a` is e^(-a / tau): about 30 ms of memory.
  public static let tau = 0.03
  public static let restingAfter = 0.08
  /// Slower than this at lift-off is not a flick.
  public static let minimumSpeed = 60.0
  public static let maximumSpeed = 9000.0
  /// Float slack on the window edge: a sample exactly one window old can measure a hair more
  /// than `window` in floating point (the oldest sample used to drop out, shrinking the window
  /// from 100 to 83 ms at 60 Hz).
  static let boundarySlack = 1e-9

  private var samples: [(t: TimeInterval, p: Vec2)] = []

  public init() {}

  public var sampleCount: Int { samples.count }

  public mutating func reset() { samples.removeAll(keepingCapacity: true) }

  public mutating func add(_ p: Vec2, at t: TimeInterval) {
    samples.append((t, p))
    samples.removeAll { t - $0.t > Self.window + Self.boundarySlack }
  }

  /// Points per second at lift-off time `t`.
  public func velocity(at t: TimeInterval) -> Vec2 {
    guard samples.count >= 2, let last = samples.last else { return .zero }
    if t - last.t > Self.restingAfter { return .zero }
    var sumW = 0.0, sumT = 0.0
    var sumP = Vec2.zero
    for s in samples {
      let w = exp(-(last.t - s.t) / Self.tau)
      sumW += w
      sumT += w * s.t
      sumP += w * s.p
    }
    let meanT = sumT / sumW
    let meanP = sumP / sumW
    var covariance = Vec2.zero
    var variance = 0.0
    for s in samples {
      let w = exp(-(last.t - s.t) / Self.tau)
      let dt = s.t - meanT
      covariance += w * dt * (s.p - meanP)
      variance += w * dt * dt
    }
    guard variance > 1e-12 else { return .zero }
    var v = covariance / variance
    let speed = simd_length(v)
    if speed < Self.minimumSpeed { return .zero }
    if speed > Self.maximumSpeed { v *= Self.maximumSpeed / speed }
    return v
  }
}

extension RubberBand {
  /// Pulls `raw` back inside `range` the way the finger-to-screen mapping does: inside, 1:1;
  /// past an edge, the iOS rubber band. `scale` converts the axis' units to screen points
  /// (zoom for a position axis, 1 for log-zoom) and `limit` is the most the band shows (points, or
  /// log-zoom units for the zoom band).
  public static func apply(_ raw: Double, in range: Interval, scale: Double, limit: Double, stiffness: Double = RubberBand.stiffness) -> Double {
    let over = range.overshoot(raw)
    if over == 0 { return raw }
    let bound = over < 0 ? range.lower : range.upper
    return bound + displayed(over * scale, limit: limit, stiffness: stiffness) / scale
  }

  /// The raw (finger) value that `apply` shows as `shown`.
  public static func remove(_ shown: Double, in range: Interval, scale: Double, limit: Double, stiffness: Double = RubberBand.stiffness) -> Double {
    let over = range.overshoot(shown)
    if over == 0 { return shown }
    let bound = over < 0 ? range.lower : range.upper
    return bound + finger(forDisplayed: over * scale, limit: limit, stiffness: stiffness) / scale
  }
}
