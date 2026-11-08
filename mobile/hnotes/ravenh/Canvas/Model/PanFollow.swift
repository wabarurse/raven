import CoreGraphics

/// How faithfully the document followed the finger during the last drag —
/// the "barriers" diagnostic. A free pan moves the content exactly with the
/// finger: `offset = start − (translation − translationAtStart)` on every
/// frame, until the content's real edge is passed (UIKit's rubber band then
/// takes over and the offset legitimately lags). Anything else — a clamp, a
/// re-centre, a settle or bake writing the offset under the finger — shows as
/// a deviation while the finger is still inside the content's range. The
/// ground view feeds it every drag frame; the gesture matrix reads the worst
/// in-range deviation through the readout (`follow=`) and asserts it is ~0.
struct PanFollow: Equatable {
  private(set) var anchorOffset: CGPoint = .zero
  private(set) var anchorTranslation: CGPoint = .zero
  private(set) var active = false
  /// The largest |offset − expected| seen on a frame whose expected offset was
  /// inside the valid range, since the last `begin`.
  private(set) var maxInRangeError: CGFloat = 0
  /// Frames inside the valid range where the finger moved but the content did not.
  private(set) var stalls = 0
  private(set) var frames = 0
  private var lastTranslation: CGPoint = .zero
  private var lastOffset: CGPoint = .zero

  /// The finger took the document at `offset`, the pan having already
  /// travelled `translation` (UIKit's begin slop — the content does not jump by it).
  mutating func begin(offset: CGPoint, translation: CGPoint) {
    self = PanFollow()
    active = true
    rebase(offset: offset, translation: translation)
  }

  /// Something legitimately moved the offset under the finger without moving
  /// the content on screen (an infinite window slide, a zoom bake's change of
  /// coordinates): carry on measuring from here.
  mutating func rebase(offset: CGPoint, translation: CGPoint) {
    anchorOffset = offset
    anchorTranslation = translation
    lastTranslation = translation
    lastOffset = offset
  }

  func expected(translation: CGPoint) -> CGPoint {
    CGPoint(x: anchorOffset.x - (translation.x - anchorTranslation.x),
            y: anchorOffset.y - (translation.y - anchorTranslation.y))
  }

  /// One frame of the drag. `range` is the valid (non-rubber-band) offset range.
  /// Returns the deviation on this frame when it counts (in range), else nil.
  @discardableResult
  mutating func frame(offset: CGPoint, translation: CGPoint, range: CGRect) -> CGFloat? {
    guard active else { return nil }
    frames += 1
    defer { lastTranslation = translation; lastOffset = offset }
    let want = expected(translation: translation)
    // Half a point of slack: UIKit rounds offsets to the pixel grid.
    guard range.insetBy(dx: -0.5, dy: -0.5).contains(want) else { return nil }
    let error = max(abs(offset.x - want.x), abs(offset.y - want.y))
    maxInRangeError = max(maxInRangeError, error)
    let fingerMoved = hypot(translation.x - lastTranslation.x, translation.y - lastTranslation.y) > 0.5
    let contentMoved = hypot(offset.x - lastOffset.x, offset.y - lastOffset.y) > 0.25
    if fingerMoved && !contentMoved { stalls += 1 }
    return error
  }

  mutating func end() { active = false }
}
