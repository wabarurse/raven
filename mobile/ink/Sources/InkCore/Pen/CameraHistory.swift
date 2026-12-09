import Foundation

/// The cameras of the last moments, so a touch sample is placed on the page with the camera it was made
/// under, not the one the frame is drawing now: the page may still be coasting when the Pencil lands,
/// and a sample that left the glass 8 ms ago belongs where the page was then.
public struct CameraHistory {
  private var entries: [(time: TimeInterval, camera: Camera)] = []
  public let capacity: Int

  public init(capacity: Int = 128) { self.capacity = max(capacity, 2) }

  public var isEmpty: Bool { entries.isEmpty }

  /// The camera has been `camera` since `time`.
  public mutating func record(_ camera: Camera, at time: TimeInterval) {
    if let last = entries.last, last.camera == camera { return }
    entries.append((time, camera))
    if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
  }

  /// The camera in force at `time`: the latest recorded at or before it, else the earliest recorded.
  public func camera(at time: TimeInterval) -> Camera? {
    guard let first = entries.first else { return nil }
    var lo = 0, hi = entries.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if entries[mid].time <= time { lo = mid + 1 } else { hi = mid }
    }
    return lo == 0 ? first.camera : entries[lo - 1].camera
  }
}

/// Feeds a `CameraHistory` from a camera source (the movement driver), stamping each change with the
/// clock of the touch timestamps.
public final class CameraRecorder: CameraObserver {
  public private(set) var history = CameraHistory()
  private let clock: () -> TimeInterval
  private weak var source: CameraSource?

  public init(source: CameraSource, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
    self.source = source
    self.clock = clock
    history.record(source.camera, at: 0)
    source.cameraObservers.add(self)
  }

  public func cameraDidChange(_ source: CameraSource) { history.record(source.camera, at: clock()) }

  /// The camera for a sample made at `time`.
  public func camera(at time: TimeInterval) -> Camera { history.camera(at: time) ?? source?.camera ?? Camera(centre: .zero, zoom: 1, viewport: .zero) }
}
