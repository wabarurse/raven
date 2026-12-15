import Foundation

/// Where the camera was when each of the last two movement gestures began: what a two-finger double tap puts back. The two taps of a double
/// tap are two gestures; the camera before the first is the page as the user left it, whatever the fingers' jitter did to it since. A snapshot
/// older than `lifetime` is not a tap's (a long-ago pan must never be restored).
public struct GestureCameraMemory {
  public static let lifetime = 2.0
  private var entries: [(time: TimeInterval, camera: Camera)] = []

  public init() {}

  public mutating func began(camera: Camera, at time: TimeInterval) {
    entries.append((time, camera))
    if entries.count > 2 { entries.removeFirst() }
  }

  /// The camera at the start of the earlier of the last two gestures, if there are two and the earlier one is recent; the memory is cleared.
  public mutating func restorable(at now: TimeInterval) -> Camera? {
    defer { entries.removeAll() }
    guard entries.count == 2, now - entries[0].time < Self.lifetime else { return nil }
    return entries[0].camera
  }
}
