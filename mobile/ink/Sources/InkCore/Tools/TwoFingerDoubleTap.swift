import Foundation
import simd

/// Two fingers tapping twice quickly = undo (as in Goodnotes), in every tool. Pure: it is fed the fingers' touches (a UIKit recognizer
/// does that) and says when the second tap of the pair is over. It decides nothing about the page and never waits for anything: it only
/// listens, beside the movement and pen recognizers.
///
/// A TAP is two fingers that land within `landingWindow` of each other, never more than two, neither bigger than a palm (`palmRadius`) nor
/// landing while the Pencil is down or was a moment ago, that move less than `travel` points and are both up within `tapDuration` of the
/// first landing. (While two fingers could still be a tap, `MovementTouchFilter` holds their movement back, so the page does not zoom.) So a pinch or a pan (which moves) and a rest of two fingers (which stays) are not taps, and a palm beside a finger is not
/// a pair. The DOUBLE tap is two taps whose second lands within `gap` of the first's end and within `nearness` of its place.
public final class TwoFingerDoubleTap {
  // Lenient on purpose (Goodnotes' own taps are loose): the fingers land up to 150 ms apart (a hand: 80 ms at most), a tap lasts up to 0.35 s, drifts up to 22 points
  // a finger, the second tap lands within 0.6 s of the first's end. A real pinch (a finger 22 points away, or fingers resting) is none of these.
  public static let landingWindow = 0.15
  public static let tapDuration = 0.35
  public static let gap = 0.6
  public static let travel = 22.0
  public static let nearness = 150.0

  private struct Finger {
    var start: Vec2
  }

  private var down: [Int: Finger] = [:]
  /// The group of touches since the glass was last empty.
  private var groupStart: TimeInterval = 0
  private var landed = 0
  private var valid = true
  private var starts: [Vec2] = []
  /// The double tap of this group has been reported already (at the first finger's lift of the second tap).
  private var fired = false
  private var first: (end: TimeInterval, centre: Vec2)?
  public let palmRadius: Double

  public init(palmRadius: Double = TouchArbiter.defaultPalmRadius) { self.palmRadius = palmRadius }

  /// A finger landed. `pencilActive`: the Pencil is down, or was a moment ago (the arbiter's word).
  public func began(_ id: Int, at point: Vec2, radius: Double, pencilActive: Bool, time: TimeInterval) {
    if down.isEmpty {
      groupStart = time
      landed = 0
      valid = true
      fired = false
      starts = []
    }
    landed += 1
    down[id] = Finger(start: point)
    starts.append(point)
    if landed > 2 || radius >= palmRadius || pencilActive || (landed == 2 && time - groupStart > Self.landingWindow) { valid = false }
  }

  public func moved(_ id: Int, to point: Vec2) {
    guard let finger = down[id] else { return }
    if simd_distance(finger.start, point) > Self.travel { valid = false }
  }

  /// A finger lifted: true when this completes the second tap of a pair. The double tap is reported at the FIRST lift of the second tap (both
  /// fingers landed, none moved far, the touch is young): waiting for the second finger to come up would add the gap between two lifts to the
  /// time to the undo. The group's last lift then reports nothing more.
  @discardableResult
  public func ended(_ id: Int, time: TimeInterval) -> Bool {
    guard down.removeValue(forKey: id) != nil else { return false }
    if down.count == 1, !fired, valid, landed == 2, time - groupStart <= Self.tapDuration, let previous = first {
      let centre = (starts[0] + starts[1]) / 2
      if groupStart - previous.end <= Self.gap, simd_distance(previous.centre, centre) <= Self.nearness {
        first = nil
        fired = true
        return true
      }
    }
    guard down.isEmpty else { return false }
    // The group is over.
    if fired { return false }
    guard valid, landed == 2, time - groupStart <= Self.tapDuration else {
      first = nil
      return false
    }
    first = (time, (starts[0] + starts[1]) / 2)
    return false
  }

  /// The system took the touches (a call, a system gesture): nothing is a tap.
  public func cancelled() {
    down.removeAll()
    first = nil
    valid = false
  }
}
