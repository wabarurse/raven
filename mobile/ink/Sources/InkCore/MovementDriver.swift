import Foundation

/// Whatever turns fingers into camera motion. The view controller, the notebook session and the
/// pull-to-add object depend on this, never on `MovementController`, so a driver backed by a
/// `UIScrollView` (the alternative the plan kept open) or a scripted replay in a test replaces the
/// physics without touching them. It refines `CameraSource`, the read side the renderer and the
/// HUD use.
///
/// Contract: time is passed in (touch timestamps for input, the display link's for `step`); the
/// driver tells its `cameraObservers` after every change of the camera and its `touchObservers`
/// as fingers go down, move and lift; a new touch takes over from wherever the camera is.
public protocol MovementDriver: CameraSource {
  var limits: CameraLimits { get }
  var layout: NotebookLayout { get }
  var phase: MovementPhase { get }
  /// The camera is moving on its own (momentum, spring, glide): the owner must keep calling `step`.
  var isAnimating: Bool { get }
  /// Screen points the camera is pulled past the end of the content (positive past the bottom).
  var bottomOvershoot: Double { get }
  var touchObservers: ObserverList<MovementTouchObserver> { get }

  func touchesChanged(_ sample: TouchSample, at time: TimeInterval)
  func touchesEnded(at time: TimeInterval)
  func touchesCancelled(at time: TimeInterval)
  func step(at time: TimeInterval)
  /// A Pencil landed: a page that is coasting on its momentum stops where it is, so the ink goes where the
  /// tip touched. A spring back from an edge or a zoom bounce, or a glide, still finishes (they end somewhere
  /// fixed and the camera history places the samples). A no-op for a driver with no momentum.
  func stopMomentum()

  /// The view changed size (rotation, split view).
  func setViewport(_ size: Vec2)
  /// The notebook changed shape (a page was added).
  func setLayout(_ layout: NotebookLayout)
  /// Puts the camera somewhere, clamped, with no animation (launch flags, tests).
  func jump(to camera: Camera)
  /// Moves, animated, so the top of `frame` (and the layout's top padding above it) is at the top
  /// of the screen, at the zoom the camera rests at.
  func glide(toTopOf frame: PageFrame)
}

extension MovementDriver {
  public var isAnimating: Bool { phase == .free }
  public func stopMomentum() {}
}
