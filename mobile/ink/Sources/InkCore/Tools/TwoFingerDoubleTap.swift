import Foundation
import simd

/// Two fingers tapping twice quickly = undo (as in Goodnotes), in every tool. Pure: it is fed the fingers' touches (a UIKit recognizer
/// does that) and says when the second tap of the pair is over. It decides nothing about the page and never waits for anything: it only
/// listens, beside the movement and pen recognizers.
///
/// A TAP is two fingers that land within `landingWindow` of each other, never more than two, that move less than `travel` points and are both
/// up within `tapDuration` of the first landing. So a pinch or a pan (which moves) and a rest of two fingers (which stays) are not taps.
///
/// **Palms are not counted, and the Pencil's grace is not a wait.** A touch that is palm-sized (`palmRadius`, at landing or later), or that
/// landed while the Pencil was down (the hand that writes rests its palm and knuckles on the glass), is ignored altogether: it is neither one of
/// the two fingers nor a third. It may still be down when the fingers tap; it may lift in between. A tap right after the Pencil's lift counts at
/// once (0 ms of cooldown: the arbiter's grace protects a pinch from the writing hand, but two fingers tapping are not a pinch; the first version
/// of this class threw away every tap within 0.4 s of the Pencil, and counted a resting palm as a third finger, so "write, then double tap" failed). The DOUBLE tap is two taps whose second lands within `gap` of the first's end and within `nearness` of its place.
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
    var landed: TimeInterval
  }

  private var down: [Int: Finger] = [:]
  /// Touches that are not fingers of a tap (palms, the writing hand's knuckles) while they are down.
  private var ignored: Set<Int> = []
  /// The group of touches since the glass was last empty.
  private var groupStart: TimeInterval = 0
  private var landed = 0
  private var valid = true
  private var starts: [Vec2] = []
  /// The double tap of this group has been reported already (at the first finger's lift of the second tap).
  private var fired = false
  private var first: (end: TimeInterval, centre: Vec2)?
  public let palmRadius: Double
  /// A new group of counted fingers began to land (the first finger of a possible tap): the page is where the tap found it, a moment to take a
  /// snapshot of the camera (`GestureCameraMemory`).
  public var onGroupBegan: (() -> Void)?

  public init(palmRadius: Double = TouchArbiter.defaultPalmRadius) { self.palmRadius = palmRadius }

  /// A touch landed. `pencilDown`: the Pencil is on the glass now (a touch that lands beside it is the writing hand's, not a finger's tap).
  public func began(_ id: Int, at point: Vec2, radius: Double, pencilDown: Bool, time: TimeInterval) {
    if radius >= palmRadius || pencilDown {
      ignored.insert(id)
      return
    }
    // A touch that has rested longer than a tap lasts (a knuckle or a thumb of the hand that holds the iPad) is not a finger of a tap.
    for (other, finger) in down where time - finger.landed > Self.tapDuration {
      down.removeValue(forKey: other)
      ignored.insert(other)
    }
    if down.isEmpty {
      groupStart = time
      landed = 0
      valid = true
      fired = false
      starts = []
      onGroupBegan?()
    }
    landed += 1
    down[id] = Finger(start: point, landed: time)
    starts.append(point)
    if landed > 2 || (landed == 2 && time - groupStart > Self.landingWindow) { valid = false }
  }

  /// A touch moved (`radius`: how big its contact reads now: a finger that turns into a palm is not a tap).
  public func moved(_ id: Int, to point: Vec2, radius: Double) {
    if ignored.contains(id) { return }
    guard let finger = down[id] else { return }
    if radius >= palmRadius {
      // It was a finger, it reads as a palm now: out of the count, and the pair it made is broken.
      down.removeValue(forKey: id)
      ignored.insert(id)
      valid = false
      return
    }
    if simd_distance(finger.start, point) > Self.travel { valid = false }
  }

  /// A finger lifted: true when this completes the second tap of a pair. The double tap is reported at the FIRST lift of the second tap (both
  /// fingers landed, none moved far, the touch is young): waiting for the second finger to come up would add the gap between two lifts to the
  /// time to the undo. The group's last lift then reports nothing more.
  @discardableResult
  public func ended(_ id: Int, time: TimeInterval) -> Bool {
    if ignored.remove(id) != nil { return false }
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
    ignored.removeAll()
    first = nil
    valid = false
  }
}
