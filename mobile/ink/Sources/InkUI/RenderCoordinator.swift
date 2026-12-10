#if canImport(UIKit)
import UIKit
import InkCore

/// The frame scheduler: owns the display link, the "needs a frame" flag and the frame
/// statistics, so the view controller does wiring and nothing else, and stroke uploads or Pencil
/// input (later steps) wake the same loop without landing in the view controller.
///
/// The rule "nothing is drawn while idle": the display link sleeps. Anything that changes what is
/// on screen calls `setNeedsRender()` (the camera, the document and, from step 2, the stroke
/// store, are observed here); each tick advances the movement driver to the frame's target time,
/// draws if needed, and goes back to sleep once nothing moves and nothing is pending.
public final class RenderCoordinator: CameraObserver, DocumentObserver, StrokeStoreObserver, ImageStoreObserver, ToolCursorObserver, SelectionObserver {
  /// Draws one frame for the camera; false means nothing could be drawn into (no drawable yet), so
  /// the frame stays pending.
  public typealias Draw = (Camera) -> Bool

  private let movement: MovementDriver
  private let draw: Draw
  private var loop: RenderLoop?
  private var stats = FrameStatistics(slot: 1.0 / 60)
  private var needsRender = true

  /// After every tick: whether a frame was drawn. The host updates what depends on the camera
  /// each frame (the pull hint) and the test readout here.
  public var onTick: ((_ drew: Bool, _ frameStart: CFTimeInterval) -> Void)?
  /// The loop went to sleep: the last frame of a run has been drawn.
  public var onSleep: (() -> Void)?
  /// First thing in every tick, after the camera has been advanced and before anything is drawn: the pen path consumes
  /// the samples that arrived since the last frame here, so the frame shows the newest. Whatever it changes
  /// (the live stroke) wakes this coordinator through the stroke store's observer, in the same tick.
  public var onFrameStart: ((_ link: CADisplayLink) -> Void)?
  /// Called with the frame's `targetTimestamp` just before the movement driver is stepped and with nil right after:
  /// the cameras the step makes reach the glass at that time (the camera recorder stamps them with it).
  public var cameraStamp: ((_ time: TimeInterval?) -> Void)?

  public init(movement: MovementDriver, document: Document, strokes: StrokeStore, images: ImageStore? = nil, draw: @escaping Draw) {
    self.movement = movement
    self.draw = draw
    loop = RenderLoop { [weak self] link in self?.tick(link) }
    movement.cameraObservers.add(self)
    document.observers.add(self)
    strokes.observers.add(self)
    images?.observers.add(self)
  }

  deinit { loop?.invalidate() }

  // MARK: Waking

  /// Something that is on screen changed: draw a frame (and wake the display link).
  public func setNeedsRender() {
    needsRender = true
    loop?.wake()
  }

  public func cameraDidChange(_ source: CameraSource) { setNeedsRender() }

  public func document(_ document: Document, didChange change: DocumentChange) { setNeedsRender() }

  /// Ink changed on some page: a frame redraws it (a page out of view costs nothing: the renderer
  /// only marks its buffers).
  public func strokeStore(_ store: StrokeStore, page: PageID, didChange change: StrokeChange) {
    // A page read from the file (ahead of the view, on the load queue) changes no pixel: a page in view is read
    // before it is drawn, so nothing waits for this.
    if case .loaded = change { return }
    setNeedsRender()
  }

  /// An image was added, removed, moved or put back: a frame draws it. (A page's images read from the file ahead of the view change no
  /// pixel: a page in view is read before it is drawn.)
  public func imageStore(_ store: ImageStore, page: PageID, didChange change: ImageChange) {
    if case .loaded = change { return }
    setNeedsRender()
  }

  /// A tool's ring appeared, moved or went: a frame draws it.
  public func toolCursorDidChange(_ cursor: ToolCursor) { setNeedsRender() }

  /// A selection was made, lifted, moved or dropped: a frame draws it (its box, its layer, the page without its hidden strokes).
  public func selectionDidChange(_ state: SelectionState) { setNeedsRender() }

  // MARK: Statistics

  /// One display slot: 1/120 on ProMotion, 1/60 elsewhere.
  public func setMaximumFramesPerSecond(_ fps: Int) { stats.slot = 1.0 / Double(max(fps, 60)) }

  /// The display link must run this tick even if nothing else asks (samples are waiting in the pen's queue).
  public func wake() { loop?.wake() }

  public func frameSnapshot(now: CFTimeInterval = CACurrentMediaTime()) -> FrameSnapshot { stats.snapshot(now: now) }

  /// A new gesture from rest starts a new measurement; one that interrupts motion continues it.
  public func gestureBegan() {
    if movement.phase == .idle { stats.reset() }
  }

  public func invalidate() {
    loop?.invalidate()
    loop = nil
  }

  // MARK: The tick

  private func tick(_ link: CADisplayLink) {
    let started = CACurrentMediaTime()
    cameraStamp?(link.targetTimestamp)
    movement.step(at: link.targetTimestamp)
    cameraStamp?(nil)
    onFrameStart?(link)

    var drew = false
    if needsRender {
      needsRender = false
      if movement.camera.viewport.x > 0 {
        drew = draw(movement.camera)
        if !drew { needsRender = true }
      }
    }
    if drew { stats.record(timestamp: link.timestamp, work: CACurrentMediaTime() - started) }
    onTick?(drew, started)
    if !movement.isAnimating && !needsRender {
      loop?.sleep()
      stats.idle()
      onSleep?()
    }
  }
}
#endif
