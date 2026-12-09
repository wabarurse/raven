import Foundation
import simd

/// The fingers on the screen at one instant, in view points. `spread` is the mean distance of
/// the touches from their centroid (zero for one finger): its ratio between two samples is the
/// pinch scale.
public struct TouchSample: Equatable {
  public var centroid: Vec2
  public var spread: Double
  public var count: Int

  public init(centroid: Vec2, spread: Double, count: Int) {
    self.centroid = centroid
    self.spread = spread
    self.count = count
  }
}

public enum MovementPhase: String, Equatable {
  /// Nothing moves: the camera is at rest.
  case idle
  /// Fingers are down: the camera follows them.
  case touching
  /// Fingers lifted: momentum, spring-back, zoom bounce or a glide to a target.
  case free
}

public protocol MovementControllerDelegate: AnyObject {
  /// A pull past the end of the last page was released past the threshold.
  func movementControllerDidRequestNewPage(_ controller: MovementController)
}

/// Turns fingers into camera motion: the physics driver of step 1.
///
/// One model for every gesture. While fingers are down the page point first touched stays under
/// the fingers' centroid, at a zoom that follows their spread: so one-finger pan, two-finger pan,
/// pinch and pinch-plus-pan are the same code path, exact by construction. Past an edge the
/// finger-to-screen map turns into iOS's rubber band. At lift-off the centroid's velocity becomes
/// momentum (iOS's deceleration rate), and anything outside its limits springs back (critically
/// damped, so nothing wobbles). A new touch at any moment takes over from wherever the camera is.
///
/// Pure and time-driven: the owner passes timestamps in (touch timestamps for input, the display
/// link's for `step`), so a test replays any gesture deterministically.
public final class MovementController: CameraSource {
  public private(set) var camera: Camera
  public private(set) var limits: CameraLimits
  public private(set) var layout: NotebookLayout
  public private(set) var phase: MovementPhase = .idle
  public let cameraObservers = ObserverList<CameraObserver>()
  public weak var delegate: MovementControllerDelegate?

  /// Past this many screen points of bottom overscroll a release adds a page.
  public static let pullThreshold = 100.0
  /// How far log-zoom may be pulled past a limit at most (the band's limit): ln 3.
  public static let zoomBandLimit = log(3.0)
  /// Below this speed (screen points per second) momentum is over.
  static let restSpeed = 10.0
  /// Below these distances a spring is over and snaps to its target.
  static let restDistance = 0.05
  static let maximumStep = 0.05

  // Gesture state.
  private var anchorPage = Vec2.zero
  private var baseZoom = 1.0
  private var baseSpread = 0.0
  private var lastCount = 0
  private var lastCentroid = Vec2.zero
  private var tracker = VelocityTracker()
  private var pullArmed = false

  // Free-motion state.
  private var velocity = Vec2.zero
  private var zoomFocus = Vec2.zero
  private var zoomVelocity = 0.0
  private var glideTarget: Vec2?
  private var lastStep: TimeInterval?
  private var hasViewport = false

  public init(layout: NotebookLayout, viewport: Vec2 = .zero) {
    let initial = CameraLimits(layout: layout, viewport: viewport)
    self.layout = layout
    limits = initial
    camera = initial.openingCamera
    if viewport.x > 0 && viewport.y > 0 { hasViewport = true }
  }

  // MARK: Reading

  public var isAnimating: Bool { phase == .free }

  /// 0 at rest, 1 when a release would add a page: how far the bottom is pulled, over the threshold.
  public var pullProgress: Double {
    guard phase != .idle else { return 0 }
    return min(max(bottomOvershoot, 0) / Self.pullThreshold, 1.5)
  }

  /// A release now would add a page.
  public var isPullArmed: Bool { phase == .touching && pullArmed }

  /// Screen points the camera is pulled past the end of the content (positive past the bottom).
  public var bottomOvershoot: Double {
    let range = limits.centreRange(axis: 1, zoom: camera.zoom)
    return (camera.centre.y - range.upper) * camera.zoom
  }

  // MARK: Environment changes

  /// Resize or rotation. The point under the screen centre stays; a page that was at the fit
  /// stays at the (new) fit; everything is then clamped, with no animation, because the system is
  /// already animating the bounds.
  public func setViewport(_ size: Vec2) {
    guard size.x > 0, size.y > 0 else { return }
    if hasViewport && camera.viewport == size { return }
    let wasAtFit = abs(camera.zoom - limits.fitZoom) < 1e-6 * max(1, limits.fitZoom)
    limits = CameraLimits(layout: layout, viewport: size)
    if !hasViewport {
      hasViewport = true
      camera = limits.openingCamera
    } else {
      var next = camera
      next.viewport = size
      if wasAtFit { next.zoom = limits.fitZoom }
      camera = limits.clamp(next)
    }
    velocity = .zero
    glideTarget = nil
    if phase == .free { phase = .idle }
    notify()
  }

  /// The document changed. The camera stays where it is (the notebook only grew); if the new
  /// limits leave it outside them it springs back.
  public func setLayout(_ newLayout: NotebookLayout) {
    layout = newLayout
    let wasAtFit = abs(camera.zoom - limits.fitZoom) < 1e-6 * max(1, limits.fitZoom)
    limits = CameraLimits(layout: newLayout, viewport: camera.viewport)
    if wasAtFit && camera.zoom != limits.fitZoom {
      camera = camera.zoomed(to: limits.fitZoom, about: camera.viewport / 2)
    }
    if phase == .idle && !limits.isAtRest(camera) { enterFree(at: nil) }
    notify()
  }

  /// Puts the camera somewhere, clamped, with no animation (launch flags, tests).
  public func jump(to target: Camera) {
    camera = limits.clamp(target)
    velocity = .zero
    glideTarget = nil
    phase = .idle
    notify()
  }

  /// Springs the centre to `target` (clamped), as after a page is added.
  public func glide(toCentre target: Vec2) {
    let range = limits.centreRanges(zoom: camera.zoom)
    glideTarget = Vec2(range.x.clamp(target.x), range.y.clamp(target.y))
    zoomFocus = camera.viewport / 2
    velocity = .zero
    if phase != .touching { enterFree(at: nil) }
    notify()
  }

  /// The centre that shows the top of `frame` (and the layout's top padding above it) at the top
  /// of the screen, at the current zoom.
  public func centreShowingTop(of frame: PageFrame) -> Vec2 {
    let top = frame.rect.minY - layout.metrics.topPadding
    return Vec2(camera.centre.x, top + camera.viewport.y / (2 * camera.zoom))
  }

  // MARK: Fingers

  public func touchesChanged(_ sample: TouchSample, at time: TimeInterval) {
    guard sample.count > 0, hasViewport else { return }
    let before = camera
    if phase != .touching || sample.count != lastCount {
      beginOrRebase(sample)
    }
    lastCount = sample.count
    lastCentroid = sample.centroid
    tracker.add(sample.centroid, at: time)

    var rawZoom = baseZoom
    if sample.count >= 2, baseSpread > 1, sample.spread > 0 { rawZoom = baseZoom * sample.spread / baseSpread }
    let zoom = bandedZoom(rawZoom)

    let vp = camera.viewport
    let rawCentre = anchorPage - (sample.centroid - vp / 2) / zoom
    let ranges = limits.centreRanges(zoom: zoom)
    let centre = Vec2(
      RubberBand.apply(rawCentre.x, in: ranges.x, scale: zoom, limit: vp.x),
      RubberBand.apply(rawCentre.y, in: ranges.y, scale: zoom, limit: vp.y))
    camera = Camera(centre: centre, zoom: zoom, viewport: vp)
    pullArmed = bottomOvershoot >= Self.pullThreshold
    // A resting finger does not redraw anything.
    if camera != before { notify() }
  }

  /// All fingers lifted. Starts momentum and spring-back; adds a page if a pull is armed.
  public func touchesEnded(at time: TimeInterval) {
    guard phase == .touching else { return }
    let v = tracker.velocity(at: time)
    velocity = Vec2(-v.x, -v.y) / camera.zoom
    zoomFocus = lastCentroid
    let request = pullArmed
    pullArmed = false
    lastCount = 0
    enterFree(at: time)
    if request { delegate?.movementControllerDidRequestNewPage(self) }
    notify()
  }

  /// The system took the touches away: settle without momentum and without adding a page.
  public func touchesCancelled(at time: TimeInterval) {
    guard phase == .touching else { return }
    velocity = .zero
    zoomFocus = lastCentroid
    pullArmed = false
    lastCount = 0
    enterFree(at: time)
    notify()
  }

  // MARK: Time

  /// Advances momentum, springs and glides to `time`. Call once per display frame while
  /// `isAnimating`; harmless otherwise.
  public func step(at time: TimeInterval) {
    guard phase == .free else { lastStep = nil; return }
    guard let last = lastStep else { lastStep = time; return }
    lastStep = time
    let dt = min(max(time - last, 0), Self.maximumStep)
    guard dt > 0 else { return }
    advance(by: dt)
    notify()
  }

  // MARK: Internals

  private func enterFree(at time: TimeInterval?) {
    phase = .free
    lastStep = time
    if limits.isAtRest(camera), velocity == .zero, glideTarget == nil {
      phase = .idle
      lastStep = nil
    }
  }

  private func beginOrRebase(_ s: TouchSample) {
    // A new touch takes over from wherever the camera is: stop everything.
    phase = .touching
    velocity = .zero
    zoomVelocity = 0
    glideTarget = nil
    lastStep = nil
    tracker.reset()
    pullArmed = false

    let zoom = camera.zoom
    let logRange = Interval(log(limits.minZoom), log(limits.maxZoom))
    baseZoom = exp(RubberBand.remove(log(zoom), in: logRange, scale: 1, limit: Self.zoomBandLimit))
    baseSpread = s.spread
    let vp = camera.viewport
    let ranges = limits.centreRanges(zoom: zoom)
    let rawCentre = Vec2(
      RubberBand.remove(camera.centre.x, in: ranges.x, scale: zoom, limit: vp.x),
      RubberBand.remove(camera.centre.y, in: ranges.y, scale: zoom, limit: vp.y))
    anchorPage = rawCentre + (s.centroid - vp / 2) / zoom
  }

  private func bandedZoom(_ raw: Double) -> Double {
    let logRange = Interval(log(limits.minZoom), log(limits.maxZoom))
    return exp(RubberBand.apply(log(raw), in: logRange, scale: 1, limit: Self.zoomBandLimit))
  }

  private func advance(by dt: Double) {
    var cam = camera

    // Zoom bounce: log-zoom springs to the nearest limit about the last pinch point.
    let target = limits.clampZoom(cam.zoom)
    if target != cam.zoom || zoomVelocity != 0 {
      let (x, v) = Spring.advance(offset: log(cam.zoom / target), velocity: zoomVelocity, dt: dt)
      if abs(x) < 1e-4 && abs(v) < 1e-3 {
        cam = cam.zoomed(to: target, about: zoomFocus)
        zoomVelocity = 0
      } else {
        cam = cam.zoomed(to: target * exp(x), about: zoomFocus)
        zoomVelocity = v
      }
    }

    // Each axis: glide, spring back inside its range, or coast.
    let ranges = limits.centreRanges(zoom: cam.zoom)
    var centre = cam.centre
    for axis in 0..<2 {
      let range = axis == 0 ? ranges.x : ranges.y
      var position = centre[axis]
      var v = velocity[axis]
      if let glide = glideTarget {
        let (x, nv) = Spring.advance(offset: position - glide[axis], velocity: v, dt: dt)
        position = glide[axis] + x
        v = nv
      } else {
        let over = range.overshoot(position)
        if over != 0 {
          let bound = position < range.lower ? range.lower : range.upper
          let (x, nv) = Spring.advance(offset: over, velocity: v, dt: dt)
          position = bound + x
          v = nv
        } else if abs(v) * cam.zoom > Self.restSpeed {
          let (delta, nv) = Decay.advance(velocity: v, dt: dt)
          position += delta
          v = nv
        } else {
          v = 0
        }
      }
      centre[axis] = position
      velocity[axis] = v
    }
    cam.centre = centre
    camera = cam

    settleIfDone()
  }

  /// Snaps springs that have arrived and ends the free phase when nothing is left to move.
  private func settleIfDone() {
    let z = camera.zoom
    if let glide = glideTarget {
      let d = (camera.centre - glide) * z
      if abs(d.x) < Self.restDistance && abs(d.y) < Self.restDistance && simd_length(velocity) * z < 1 {
        camera.centre = glide
        glideTarget = nil
        velocity = .zero
      }
    } else {
      let ranges = limits.centreRanges(zoom: z)
      for axis in 0..<2 {
        let range = axis == 0 ? ranges.x : ranges.y
        let over = range.overshoot(camera.centre[axis])
        if over != 0, abs(over) * z < Self.restDistance, abs(velocity[axis]) * z < 1 {
          camera.centre[axis] = range.clamp(camera.centre[axis])
          velocity[axis] = 0
        }
      }
    }
    let zoomDone = camera.zoom == limits.clampZoom(camera.zoom) && zoomVelocity == 0
    let moving = simd_length(velocity) * z > Self.restSpeed
    if zoomDone && glideTarget == nil && !moving && limits.isAtRest(camera) {
      velocity = .zero
      phase = .idle
      lastStep = nil
    }
  }

  private func notify() {
    cameraObservers.notify { $0.cameraDidChange(self) }
  }
}
