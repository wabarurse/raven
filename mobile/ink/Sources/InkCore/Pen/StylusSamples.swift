import Foundation

/// Where a stylus sample came from: it decides the defaults (a finger has no force and draws only when
/// the "pencil only" setting is off).
public enum StylusKind: Equatable {
  case pencil
  case finger
}

/// One touch sample as the input layer reports it: the position in VIEW points and everything else the
/// hardware gave. Nothing here knows the camera: the pen tool maps it to page units with the camera that
/// was current at the sample's time.
public struct ViewSample: Equatable {
  public var position: Vec2
  /// The touch timestamp (seconds since boot: the clock of `UIEvent.timestamp`, `CACurrentMediaTime`).
  public var time: TimeInterval
  /// Force as a fraction of the device's maximum possible force, 0...1. Meaningful only with `hasForce`
  /// (a finger, and a Pencil before its first force estimate, have none).
  public var force: Double
  public var hasForce: Bool
  /// Pencil altitude: 0 flat on the glass, pi/2 upright. Recorded for later nibs (a shading or a
  /// chisel nib reads tilt); the pen nib does not use it.
  public var altitude: Double
  /// Pencil azimuth, radians in the view's plane. Recorded, unused by the pen nib.
  public var azimuth: Double
  /// UIKit's estimation index: the sample's force (and angles) are estimates until a later update with the
  /// same index arrives (`touchesEstimatedPropertiesUpdated`). Nil when nothing is outstanding.
  public var estimationIndex: Int?

  public init(
    position: Vec2, time: TimeInterval, force: Double = 0, hasForce: Bool = false,
    altitude: Double = .pi / 2, azimuth: Double = 0, estimationIndex: Int? = nil
  ) {
    self.position = position
    self.time = time
    self.force = force
    self.hasForce = hasForce
    self.altitude = altitude
    self.azimuth = azimuth
    self.estimationIndex = estimationIndex
  }
}

/// The same sample in PAGE units, which is all the stroke builder ever sees.
public struct PenSample: Equatable {
  public var point: Vec2
  public var time: TimeInterval
  public var force: Double
  public var hasForce: Bool
  public var altitude: Double
  public var azimuth: Double
  public var estimationIndex: Int?

  public init(
    point: Vec2, time: TimeInterval, force: Double = 0, hasForce: Bool = false,
    altitude: Double = .pi / 2, azimuth: Double = 0, estimationIndex: Int? = nil
  ) {
    self.point = point
    self.time = time
    self.force = force
    self.hasForce = hasForce
    self.altitude = altitude
    self.azimuth = azimuth
    self.estimationIndex = estimationIndex
  }

  /// The view sample mapped through `camera` onto the page whose top-left is at `pageOrigin` in notebook space.
  public init(_ view: ViewSample, camera: Camera, pageOrigin: Vec2) {
    self.init(
      point: camera.notebookPoint(fromView: view.position) - pageOrigin, time: view.time, force: view.force,
      hasForce: view.hasForce, altitude: view.altitude, azimuth: view.azimuth, estimationIndex: view.estimationIndex)
  }
}

/// What one touch event delivered: every coalesced sample (240 Hz for a Pencil, not one per frame) in
/// time order, and the system's prediction of where the pen goes next.
public struct StylusBatch: Equatable {
  public var kind: StylusKind
  public var samples: [ViewSample]
  /// Predicted samples: drawn as a provisional tail, replaced by the next batch, never committed.
  public var predicted: [ViewSample]

  public init(kind: StylusKind, samples: [ViewSample], predicted: [ViewSample] = []) {
    self.kind = kind
    self.samples = samples
    self.predicted = predicted
  }
}

/// Why a stroke in progress is stopped from outside.
public enum InterruptReason: Equatable {
  /// A second finger landed (a pinch or a two-finger pan begins).
  case secondFinger
  /// The app is leaving the foreground.
  case appResigned
  /// The user chose another tool.
  case toolChanged
  /// The system cancelled the touch.
  case systemCancelled
}

/// Where the input layer sends stylus samples. The input path (the recognizer, the queue that
/// batches samples for the frame) talks only to this; which tool is on the other end is the
/// `ToolController`'s business, so the eraser and the lasso plug in without touching the input path.
public protocol StylusInputSink: AnyObject {
  func stylusBegan(_ batch: StylusBatch)
  func stylusMoved(_ batch: StylusBatch)
  func stylusEnded(_ batch: StylusBatch)
  func stylusCancelled(_ reason: InterruptReason)
  /// The Pencil's real force for an estimated sample arrived late.
  func stylusForceUpdated(estimationIndex: Int, force: Double)
}
