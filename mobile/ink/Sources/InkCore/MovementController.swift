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

/// Told about the fingers' progress by whatever drives the camera: pull-to-add reads the dwell
/// time past the threshold from these, and later tools can tell "a finger is moving the page"
/// from "the page is coasting".
public protocol MovementTouchObserver: AnyObject {
  /// A touch sample was applied (the camera already follows it).
  func movement(_ source: CameraSource, didApplyTouchesAt time: TimeInterval)
  /// All fingers lifted (or the system took them: `cancelled`). The camera is already in its
  /// free phase, so an observer may ask it to glide somewhere.
  func movement(_ source: CameraSource, didEndTouchesAt time: TimeInterval, cancelled: Bool)
}

/// Turns fingers into camera motion: the physics driver of step 1.
///
/// One model for every gesture. While fingers are down the page point first touched stays under
/// the fingers' centroid, at a zoom that follows their spread: so one-finger pan, two-finger pan,
/// pinch and pinch-plus-pan are the same code path, exact by construction. Past an edge the
/// finger-to-screen map turns into iOS's rubber band. At lift-off the centroid's velocity becomes
/// momentum (iOS's deceleration rate), and anything outside its limits springs back (critically
/// damped, so nothing wobbles): an edge per axis, a zoom past a limit as one `ZoomBounce`.
/// A new touch at any moment takes over from wherever the camera is.
///
/// Pure and time-driven: the owner passes timestamps in (touch timestamps for input, the display
/// link's for `step`), so a test replays any gesture deterministically.
public final class MovementController: MovementDriver {
  public private(set) var camera: Camera
  public private(set) var limits: CameraLimits
  public private(set) var layout: NotebookLayout
  public private(set) var phase: MovementPhase = .idle
  public let cameraObservers = ObserverList<CameraObserver>()
  public let touchObservers = ObserverList<MovementTouchObserver>()

  /// How far log-zoom may be pulled past a limit at most (the band's limit): ln 1.6.
  public static let zoomBandLimit = log(MovementTuning.zoomBandMaxFactor)
  /// Below this speed (screen points per second) momentum is over.
  static let restSpeed = MovementTuning.restSpeed
  /// Below this distance (and speed) a spring is over and snaps to its target.
  static let restDistance = MovementTuning.restDistance
  static let maximumStep = 0.05

  // Gesture state.
  private var anchorPage = Vec2.zero
  /// Where the fingers' centroid was when the gesture began or was rebased, and how far past its
  /// range the camera already was then (page units, zero unless a finger landed on a band).
  private var baseCentroid = Vec2.zero
  private var baseOvershoot = Vec2.zero
  private var baseZoom = 1.0
  private var baseSpread = 0.0
  private var lastCount = 0
  private var lastCentroid = Vec2.zero
  private var tracker = VelocityTracker()

  // Free-motion state.
  private var velocity = Vec2.zero
  private var zoomFocus = Vec2.zero
  private var bounce: ZoomBounce?
  private var glideTarget: Vec2?
  /// The notebook y a glide shows at the top of the screen (the target is derived from it, at the
  /// zoom the camera rests at, so it follows a zoom bounce and a resize).
  private var glideTop: Double?
  /// Per axis: the velocity is a fling's momentum (true) or left over from a spring (false). Only
  /// momentum coasts; a spring that brings an axis back inside its range ends there.
  private var coasting = [false, false]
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


  /// Screen points the camera is pulled past the end of the content (positive past the bottom).
  public var bottomOvershoot: Double {
    let range = limits.centreRange(axis: 1, zoom: camera.zoom)
    return (camera.centre.y - range.upper) * camera.zoom
  }

  // MARK: Environment changes

  /// Resize or rotation. The point under the screen centre stays; a page that was at the fit
  /// stays at the (new) fit. A camera at rest is clamped at once, with no animation, because the
  /// system is already animating the bounds. A camera in motion keeps going (O8: a live split-view
  /// resize used to cancel the springs and snap): momentum carries on, an edge spring or a glide
  /// re-targets the new limits, a zoom bounce is re-aimed at the new fit, and fingers on the glass
  /// keep their anchored point (the next sample places the camera for the new viewport).
  public func setViewport(_ size: Vec2) {
    guard size.x > 0, size.y > 0 else { return }
    if hasViewport && camera.viewport == size { return }
    let wasAtFit = abs(camera.zoom - limits.fitZoom) < 1e-6 * max(1, limits.fitZoom)
    let bouncingToFit = bounce.map { abs($0.targetZoom - limits.fitZoom) < 1e-6 * max(1, limits.fitZoom) } ?? false
    limits = CameraLimits(layout: layout, viewport: size)
    if !hasViewport {
      hasViewport = true
      camera = limits.openingCamera
      notify()
      return
    }
    var next = camera
    next.viewport = size
    if wasAtFit { next.zoom = limits.fitZoom }
    zoomFocus = Vec2(min(max(zoomFocus.x, 0), size.x), min(max(zoomFocus.y, 0), size.y))
    switch phase {
    case .idle:
      camera = limits.clamp(next)
    case .touching:
      camera = next
    case .free:
      camera = next
      retarget(bouncingToFit: bouncingToFit)
    }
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
    if phase == .idle {
      if !limits.isAtRest(camera) { enterFree(at: nil) }
    } else if phase == .free {
      retarget()
    }
    notify()
  }

  /// Puts the camera somewhere, clamped, with no animation (launch flags, tests).
  public func jump(to target: Camera) {
    camera = limits.clamp(target)
    velocity = .zero
    bounce = nil
    clearGlide()
    phase = .idle
    notify()
  }

  /// Springs the camera so the top of `frame` (and the layout's top padding above it) is at the
  /// top of the screen, as after a page is added. If the zoom is past a limit and bouncing back
  /// (a pull released while pinched below the fit), the bounce is re-aimed at the new place, so
  /// the camera lands there instead of the glide being dropped (O7).
  public func glide(toTopOf frame: PageFrame) {
    glideTop = frame.rect.minY - layout.metrics.topPadding
    zoomFocus = camera.viewport / 2
    velocity = .zero
    coasting = [false, false]
    if phase != .touching {
      phase = .free
      retarget()
    }
    notify()
  }

  /// The centre that shows notebook y `top` at the top of the screen, at `zoom`, clamped.
  private func glideCentre(top: Double, zoom: Double) -> Vec2 {
    let ranges = limits.centreRanges(zoom: zoom)
    return Vec2(ranges.x.clamp(camera.centre.x), ranges.y.clamp(top + camera.viewport.y / (2 * zoom)))
  }

  private func clearGlide() {
    glideTarget = nil
    glideTop = nil
  }

  /// Re-aims whatever is in flight at the current limits and glide top. A zoom past a limit (or
  /// an unfinished bounce, or a glide asked for during one) is one `ZoomBounce` about its focus
  /// that lands at the clamped rest, or at the glide's place; otherwise an edge spring or a glide
  /// re-derives its target.
  private func retarget(bouncingToFit: Bool = false) {
    // A bounce that was on its way to the fit (a pinch below it) lands on the new fit, the way a
    // camera at rest at the fit stays at the fit.
    let restZoom = bouncingToFit ? limits.fitZoom : limits.clampZoom(camera.zoom)
    let outside = restZoom != camera.zoom
    if outside || bounce != nil {
      let destination = glideTop.map { glideCentre(top: $0, zoom: restZoom) }
      if outside || destination != nil {
        bounce = ZoomBounce(from: camera, focus: zoomFocus, limits: limits, destination: destination, zoom: restZoom)
        glideTarget = nil
        velocity = .zero
        coasting = [false, false]
      } else {
        bounce = nil
      }
    } else if let top = glideTop {
      glideTarget = glideCentre(top: top, zoom: camera.zoom)
    }
    if phase == .free {
      settleIfDone()
    }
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
    let ranges = limits.centreRanges(zoom: zoom)
    var centre = Vec2.zero
    for axis in 0..<2 {
      let range = axis == 0 ? ranges.x : ranges.y
      // The centre that keeps the first-touched page point under the centroid where the gesture
      // began, at this zoom. It is a pure function of zoom: where it would leave the range (a page
      // narrower than the screen, an edge moving with the zoom) it is clamped HARD, so a pinch
      // never slides the page after the fact; inside the range the page point is under the
      // fingers exactly.
      let atZoom = anchorPage[axis] - (baseCentroid[axis] - vp[axis] / 2) / zoom - baseOvershoot[axis]
      // Then the fingers' own movement since: 1:1 inside the range, the rubber band past it.
      let raw = range.clamp(atZoom) + baseOvershoot[axis] - (sample.centroid[axis] - baseCentroid[axis]) / zoom
      centre[axis] = RubberBand.apply(raw, in: range, scale: zoom, limit: MovementTuning.bandTravel(extent: vp[axis]))
    }
    camera = Camera(centre: centre, zoom: zoom, viewport: vp)
    // A resting finger does not redraw anything.
    if camera != before { notify() }
    touchObservers.notify { $0.movement(self, didApplyTouchesAt: time) }
  }

  /// All fingers lifted. Starts momentum and spring-back.
  public func touchesEnded(at time: TimeInterval) {
    guard phase == .touching else { return }
    let v = tracker.velocity(at: time)
    velocity = Vec2(-v.x, -v.y) / camera.zoom
    coasting = [velocity.x != 0, velocity.y != 0]
    zoomFocus = lastCentroid
    lastCount = 0
    enterFree(at: time)
    touchObservers.notify { $0.movement(self, didEndTouchesAt: time, cancelled: false) }
    notify()
  }

  /// The system took the touches away: settle without momentum and without adding a page.
  public func touchesCancelled(at time: TimeInterval) {
    guard phase == .touching else { return }
    velocity = .zero
    zoomFocus = lastCentroid
    lastCount = 0
    enterFree(at: time)
    touchObservers.notify { $0.movement(self, didEndTouchesAt: time, cancelled: true) }
    notify()
  }

  /// The Pencil came down on a coasting page: the fling's momentum ends here (and with it the free phase, unless a
  /// spring, a bounce or a glide is still on its way to a fixed place). Fingers are not affected (they have their
  /// own path: a touch already takes over from wherever the camera is).
  public func stopMomentum() {
    guard phase == .free else { return }
    coasting = [false, false]
    if bounce == nil && glideTarget == nil {
      // What is left of the velocity is an edge spring's: it restarts from rest, which a critically damped spring
      // reaches without a wobble.
      velocity = .zero
    }
    settleIfDone()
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
    startZoomBounceIfNeeded()
    if limits.isAtRest(camera), velocity == .zero, glideTarget == nil, bounce == nil {
      phase = .idle
      lastStep = nil
    }
  }

  /// Zoom past a limit: zoom springs back about the last pinch point and the centre is carried to
  /// where the camera will rest (see `ZoomBounce`). Momentum is dropped, as UIScrollView does.
  private func startZoomBounceIfNeeded() {
    guard limits.clampZoom(camera.zoom) != camera.zoom else { return }
    bounce = ZoomBounce(from: camera, focus: zoomFocus, limits: limits, destination: nil)
    clearGlide()
    velocity = .zero
    coasting = [false, false]
  }

  private func beginOrRebase(_ s: TouchSample) {
    // A new touch takes over from wherever the camera is: stop everything.
    phase = .touching
    velocity = .zero
    coasting = [false, false]
    bounce = nil
    clearGlide()
    lastStep = nil
    tracker.reset()

    let zoom = camera.zoom
    let logRange = Interval(log(limits.minZoom), log(limits.maxZoom))
    baseZoom = exp(RubberBand.remove(log(zoom), in: logRange, scale: 1, limit: Self.zoomBandLimit, stiffness: MovementTuning.zoomBandStiffness))
    baseSpread = s.spread
    let vp = camera.viewport
    let ranges = limits.centreRanges(zoom: zoom)
    // Sideways, one finger bands like two at every zoom, as step 1 (d18a6ded) does: the page at the
    // 0.65 fit is narrower than the screen, and the owner judged that movement good. (Step 2's O2 pinned
    // the page sideways where it was exactly screen-wide, which was the fit before the 0.65 fit.)
    let rawCentre = Vec2(
      RubberBand.remove(camera.centre.x, in: ranges.x, scale: zoom, limit: MovementTuning.bandTravel(extent: vp.x)),
      RubberBand.remove(camera.centre.y, in: ranges.y, scale: zoom, limit: MovementTuning.bandTravel(extent: vp.y)))
    anchorPage = rawCentre + (s.centroid - vp / 2) / zoom
    baseCentroid = s.centroid
    baseOvershoot = rawCentre - Vec2(ranges.x.clamp(rawCentre.x), ranges.y.clamp(rawCentre.y))
  }

  private func bandedZoom(_ raw: Double) -> Double {
    let logRange = Interval(log(limits.minZoom), log(limits.maxZoom))
    return exp(RubberBand.apply(log(raw), in: logRange, scale: 1, limit: Self.zoomBandLimit, stiffness: MovementTuning.zoomBandStiffness))
  }

  private func advance(by dt: Double) {
    if var b = bounce {
      // The zoom bounce owns the whole camera until it lands.
      camera = b.advance(camera, by: dt)
      bounce = b.isDone ? nil : b
      if b.isDone { clearGlide() }
      settleIfDone()
      return
    }
    var cam = camera

    // Each axis: glide, spring back inside its range, or coast.
    let ranges = limits.centreRanges(zoom: cam.zoom)
    var centre = cam.centre
    for axis in 0..<2 {
      let range = axis == 0 ? ranges.x : ranges.y
      var position = centre[axis]
      var v = velocity[axis]
      if let glide = glideTarget {
        let (x, nv) = Spring.advance(offset: position - glide[axis], velocity: v, dt: dt, omega: MovementTuning.glideOmega)
        position = glide[axis] + x
        v = nv
      } else {
        let over = range.overshoot(position)
        if over != 0 {
          let bound = position < range.lower ? range.lower : range.upper
          let (x, nv) = Spring.advance(offset: over, velocity: v, dt: dt)
          position = bound + x
          v = nv
          coasting[axis] = false
        } else if coasting[axis] && abs(v) * cam.zoom > Self.restSpeed {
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
      if abs(d.x) < Self.restDistance && abs(d.y) < Self.restDistance && simd_length(velocity) * z < Self.restSpeed {
        camera.centre = glide
        clearGlide()
        velocity = .zero
      }
    } else {
      let ranges = limits.centreRanges(zoom: z)
      for axis in 0..<2 {
        let range = axis == 0 ? ranges.x : ranges.y
        let over = range.overshoot(camera.centre[axis])
        if over != 0, abs(over) * z < Self.restDistance, abs(velocity[axis]) * z < Self.restSpeed {
          camera.centre[axis] = range.clamp(camera.centre[axis])
          velocity[axis] = 0
        }
      }
    }
    let zoomDone = bounce == nil && camera.zoom == limits.clampZoom(camera.zoom)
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

/// The spring back from a zoom past a limit. Log-zoom springs (critically damped) to the limit;
/// the centre keeps the notebook point under the last pinch point where it is, plus a share of
/// the clamp correction (the room the resting camera must give at the edges) that grows with the
/// zoom spring's progress. So the pinch point stays put while the zoom settles, the camera lands
/// exactly on its clamped resting place, and nothing chases edges that move with the zoom.
struct ZoomBounce {
  let focusView: Vec2
  let focusPoint: Vec2
  let targetZoom: Double
  let startOffset: Double
  let correction: Vec2
  let target: Camera
  private var offset: Double
  private var velocity = 0.0
  private(set) var isDone = false

  /// `destination`: where the centre should rest (a glide), instead of where the pinch point puts it.
  /// `zoom`: where the zoom should land, if not the nearest limit (a bounce to the fit re-aimed
  /// at a new fit after a resize).
  init(from camera: Camera, focus: Vec2, limits: CameraLimits, destination: Vec2?, zoom: Double? = nil) {
    focusView = focus
    focusPoint = camera.notebookPoint(fromView: focus)
    targetZoom = zoom.map { limits.clampZoom($0) } ?? limits.clampZoom(camera.zoom)
    let unclamped = camera.zoomed(to: targetZoom, about: focus)
    if let destination {
      target = limits.clamp(Camera(centre: destination, zoom: targetZoom, viewport: camera.viewport))
    } else {
      target = limits.clamp(unclamped)
    }
    correction = target.centre - unclamped.centre
    startOffset = log(camera.zoom / targetZoom)
    offset = startOffset
  }

  mutating func advance(_ camera: Camera, by dt: Double) -> Camera {
    let (x, v) = Spring.advance(offset: offset, velocity: velocity, dt: dt)
    offset = x
    velocity = v
    if abs(x) < 3e-5 && abs(v) < 1e-3 {
      isDone = true
      return target
    }
    let progress = startOffset == 0 ? 1 : 1 - x / startOffset
    var next = camera
    next.zoom = targetZoom * exp(x)
    next.centre = next.centre(placing: focusPoint, under: focusView) + correction * progress
    return next
  }
}
