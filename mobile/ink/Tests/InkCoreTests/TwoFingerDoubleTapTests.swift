import XCTest
import simd
@testable import InkCore

/// Two fingers tapping twice quickly = undo: what is a tap, what is not (a pinch, a rest, a palm, a third finger, the Pencil), and how
/// close the two taps must be.
final class TwoFingerDoubleTapTests: XCTestCase {
  let a = Vec2(300, 400), b = Vec2(360, 400)

  /// One tap of two fingers landing `skew` apart, lifted `hold` after landing. Returns whether the second lift completed a double tap.
  @discardableResult
  func tap(_ d: TwoFingerDoubleTap, at t: TimeInterval, hold: TimeInterval = 0.08, skew: TimeInterval = 0.02, radius: Double = 20, pencil: Bool = false, at place: Vec2 = .zero,
           ids: (Int, Int) = (1, 2), moving: Double = 0) -> Bool {
    d.began(ids.0, at: a + place, radius: radius, pencilActive: pencil, time: t)
    d.began(ids.1, at: b + place, radius: radius, pencilActive: pencil, time: t + skew)
    if moving > 0 { d.moved(ids.0, to: a + place + Vec2(moving, 0)) }
    let early = d.ended(ids.0, time: t + hold)
    let late = d.ended(ids.1, time: t + hold + 0.01)
    return early || late
  }

  func testTwoQuickTapsOfTwoFingersAreADoubleTapAndTheFirstAloneIsNot() {
    let d = TwoFingerDoubleTap()
    XCTAssertFalse(tap(d, at: 10), "one tap is not a double tap")
    XCTAssertTrue(tap(d, at: 10.25), "the second, a quarter of a second later, is")
    XCTAssertFalse(tap(d, at: 10.5), "a third tap starts over: it is the first of the next pair")
    XCTAssertTrue(tap(d, at: 10.7))
  }

  func testTheDoubleTapIsReportedAtTheFirstLiftOfTheSecondTapAndOnlyOnce() {
    let d = TwoFingerDoubleTap()
    tap(d, at: 10)
    d.began(1, at: a, radius: 20, pencilActive: false, time: 10.25)
    d.began(2, at: b, radius: 20, pencilActive: false, time: 10.26)
    XCTAssertTrue(d.ended(1, time: 10.33), "reported when the first finger comes up, not when the second does")
    XCTAssertFalse(d.ended(2, time: 10.36), "and not again")
    XCTAssertFalse(tap(d, at: 10.6), "the pair is spent: the next tap starts a new one")
  }

  func testTapsTooFarApartInTimeOrPlaceAreTwoSingleTaps() {
    let d = TwoFingerDoubleTap()
    tap(d, at: 10)
    XCTAssertFalse(tap(d, at: 11.2), "more than half a second between them")
    let e = TwoFingerDoubleTap()
    tap(e, at: 10)
    XCTAssertFalse(tap(e, at: 10.25, at: Vec2(400, 0)), "far from where the first was")
  }

  func testAPinchOrPanStartIsNotATapAndANoticeableRestIsNot() {
    let d = TwoFingerDoubleTap()
    tap(d, at: 10)
    XCTAssertFalse(tap(d, at: 10.25, moving: 30), "a finger that moved 30 points is a pinch or a pan")
    XCTAssertFalse(tap(d, at: 10.5), "and it spoiled the pair it would have completed: this is a first tap again")
    let rest = TwoFingerDoubleTap()
    tap(rest, at: 10)
    XCTAssertFalse(tap(rest, at: 10.25, hold: 0.6), "two fingers resting for 0.6 s are not a tap")
  }

  func testAPalmAThirdFingerOrAFingerNextToThePencilIsNotAPair() {
    let palm = TouchArbiter.defaultPalmRadius
    let d = TwoFingerDoubleTap()
    tap(d, at: 10)
    XCTAssertFalse(tap(d, at: 10.25, radius: palm + 5), "a palm-sized contact is not a finger")
    let pencil = TwoFingerDoubleTap()
    tap(pencil, at: 10)
    XCTAssertFalse(tap(pencil, at: 10.25, pencil: true), "the Pencil is down: these touches are a hand resting")
    let three = TwoFingerDoubleTap()
    tap(three, at: 10)
    three.began(1, at: a, radius: 20, pencilActive: false, time: 10.25)
    three.began(2, at: b, radius: 20, pencilActive: false, time: 10.26)
    three.began(3, at: Vec2(330, 500), radius: 20, pencilActive: false, time: 10.27)
    three.ended(1, time: 10.33); three.ended(2, time: 10.34)
    XCTAssertFalse(three.ended(3, time: 10.35), "three fingers are not two")
    let slow = TwoFingerDoubleTap()
    tap(slow, at: 10)
    XCTAssertFalse(tap(slow, at: 10.25, skew: 0.3), "the second finger landing 0.3 s after the first is not a pair")
  }

  func testACancelledTouchForgetsTheFirstTap() {
    let d = TwoFingerDoubleTap()
    tap(d, at: 10)
    d.began(1, at: a, radius: 20, pencilActive: false, time: 10.2)
    d.cancelled()
    XCTAssertFalse(tap(d, at: 10.3))
  }
}
