import Foundation
import simd

/// The eraser: stylus batches in, ink out of the page, in the frame the samples are consumed.
///
/// **Touch-down erases.** The first sample is a tap: the disc under the ring is erased before anything moves. **The swept
/// path erases.** Every real (coalesced) sample after it adds the capsule between it and the one before, so a fast move leaves
/// no gap; predicted samples are never erased with (the ring does not run ahead of the Pencil either). **Page units.** The
/// size is a diameter in page units and is never multiplied by the zoom; the camera of each sample's time only places the
/// sample on the page. **One frame, one edit.** All the samples of a batch (a frame's worth) are cut against each page they
/// reach in one `StrokeStore.splice`, so the strokes' pieces appear in the frame the strokes vanish. The grid limits the
/// candidates to the strokes near the swept area; the page is never scanned.
///
/// The whole gesture is one undo step (`EraseCommand`, made at lift). A gesture the system interrupts keeps what it erased (it
/// is the user's action).
///
/// **A finger holds its first erasing back** (ink step 4 follow-up). The first finger of a pinch must not cut ink that
/// the second finger then restores (a 0.15 s flash). The rule: a finger's samples are kept, not erased, until the finger has
/// moved `PenTool.accidentalTravel` (3 points) or has been down `PenTool.accidentalDuration` (0.15 s), the point from which
/// a second finger no longer takes the touch back; then everything kept is erased at once (the swept path is not lost), and
/// from then on each batch erases as it comes. A tap lifts before either: it erases at lift, so a tap-erase shows after the
/// tap's own length (typically 60 to 120 ms); a finger that rests still erases at 0.15 s (the environment's `schedule`
/// calls back, so no frame or event is needed); a finger that moves erases in the frame after it passed 3 points (the first
/// frame or two of a drag). A second finger before then discards what was kept: nothing was ever cut. The ring shows from
/// touch-down (it is not an edit). The Pencil never holds back: it erases at touch-down.
public final class EraserTool: Tool {
  public let identifier = ToolID.eraser
  private let environment: ToolEnvironment

  private final class Session {
    let kind: StylusKind
    let startTime: TimeInterval
    var lastTime: TimeInterval
    var lastView: Vec2?
    var lastPoint: Vec2?
    var travel = 0.0
    var zoom: Double
    var steps: [EraseCommand.Step] = []
    /// A finger's capsules that wait for the touch to be more than the first finger of a pinch (see the type's note).
    var held: [EraserCapsule] = []
    var released: Bool
    /// Per page, the gesture's edits folded into one (what undo applies), in the order the pages were first touched.
    var composers: [StrokeEditComposer] = []

    init(kind: StylusKind, startTime: TimeInterval, zoom: Double) {
      self.kind = kind
      released = kind == .pencil
      self.startTime = startTime
      self.lastTime = startTime
      self.zoom = zoom
    }
  }

  private var session: Session?

  public init(_ environment: ToolEnvironment) { self.environment = environment }

  public var isBusy: Bool { session != nil }

  // MARK: StylusInputSink

  public func stylusBegan(_ batch: StylusBatch) {
    if session != nil { finish() }
    guard let first = batch.samples.first else { return }
    environment.eraserStatistics.reset()
    let made = Session(kind: batch.kind, startTime: first.time, zoom: environment.camera(first.time).zoom)
    session = made
    process(batch.samples)
    if !made.released {
      environment.schedule(PenTool.accidentalDuration + 0.01) { [weak self, weak made] in
        guard let self, let made, self.session === made else { return }
        made.released = true
        self.flushHeld(made)
      }
    }
  }

  public func stylusMoved(_ batch: StylusBatch) {
    guard session != nil else { return }
    process(batch.samples)
  }

  public func stylusEnded(_ batch: StylusBatch) {
    guard let s = session else { return }
    process(batch.samples)
    s.released = true
    flushHeld(s)
    finish()
  }

  public func stylusCancelled(_ reason: InterruptReason) {
    guard let s = session else { return }
    if reason == .secondFinger, !s.released {
      // The first finger of a pinch: nothing was cut, nothing is to be taken back.
      s.held.removeAll()
    } else {
      s.released = true
      flushHeld(s)
    }
    finish()
  }

  public func stylusForceUpdated(estimationIndex: Int, force: Double) {}

  // MARK: Private

  /// Erases along the samples, in one edit per page, and moves the ring to the newest one.
  private func process(_ samples: [ViewSample]) {
    guard let s = session, !samples.isEmpty else { return }
    let configuration = environment.eraser.configuration
    let radius = configuration.radius
    var capsules: [EraserCapsule] = []
    capsules.reserveCapacity(samples.count)
    var newest = s.lastPoint
    for sample in samples {
      let camera = environment.camera(sample.time)
      let p = camera.notebookPoint(fromView: sample.position)
      capsules.append(EraserCapsule(a: s.lastPoint ?? p, b: p, radius: radius))
      if let view = s.lastView { s.travel += simd_length(sample.position - view) }
      s.lastView = sample.position
      s.lastPoint = p
      s.zoom = camera.zoom
      s.lastTime = sample.time
      newest = p
    }
    s.held += capsules
    if !s.released, s.travel >= PenTool.accidentalTravel || s.lastTime - s.startTime >= PenTool.accidentalDuration { s.released = true }
    if s.released { flushHeld(s) }
    if let newest { environment.cursor.show(centre: newest, radius: radius) }
  }

  /// Erases what the session kept (everything, once it is released), in one edit per page.
  private func flushHeld(_ s: Session) {
    guard s.released, !s.held.isEmpty else { return }
    let started = ProcessInfo.processInfo.systemUptime
    let configuration = environment.eraser.configuration
    let capsules = s.held
    s.held.removeAll()
    let outcome = erase(capsules, rules: EraserRules.rules(zoom: s.zoom), mode: configuration.mode, into: s)
    environment.eraserStatistics.record(
      cpu: ProcessInfo.processInfo.systemUptime - started, candidates: outcome.candidates, cut: outcome.cut, removed: outcome.removed,
      fragments: outcome.fragments)
  }

  private struct Outcome {
    var candidates = 0, cut = 0, removed = 0, fragments = 0
  }

  /// Cuts every stroke the capsules reach, on every page they reach.
  private func erase(_ capsules: [EraserCapsule], rules: EraserRules, mode: EraserMode, into s: Session) -> Outcome {
    var total = Outcome()
    guard var box = capsules.first?.bounds else { return total }
    for c in capsules.dropFirst() { box = box.union(c.bounds) }
    let store = environment.store
    for frame in environment.layout().visibleFrames(in: box) {
      store.ensureLoaded(frame.id)
      guard let page = store.strokes(on: frame.id), page.count > 0 else { continue }
      let local = capsules.map { $0.translated(by: Vec2(-frame.rect.origin.x, -frame.rect.origin.y)) }
      let candidates = page.strokeIDs(near: box.offset(by: Vec2(-frame.rect.origin.x, -frame.rect.origin.y)), pageSize: frame.rect.size)
      total.candidates += candidates.count
      var splices: [StrokeSplice] = []
      for id in candidates {
        guard let stroke = page.stroke(id) else { continue }
        switch EraserCutter.erase(stroke, with: local, rules: rules, mode: mode) {
        case .untouched:
          continue
        case .removed:
          splices.append(StrokeSplice(id: id, fragments: []))
          total.removed += 1
        case .cut(let pieces):
          let made = pieces.map { stroke.piece(id: store.makeStrokeID(), nodes: $0) }
          splices.append(StrokeSplice(id: id, fragments: made))
          total.cut += 1
          total.fragments += made.count
        }
      }
      guard !splices.isEmpty else { continue }
      let composer = s.composers.first { $0.page == frame.id } ?? {
        let made = StrokeEditComposer(page: page)
        s.composers.append(made)
        return made
      }()
      composer.willRemove(splices.map { $0.id }, from: page)
      if let edit = store.splice(splices, on: frame.id) {
        composer.record(edit)
        s.steps.append(EraseCommand.Step(page: frame.id, edit: edit))
      }
    }
    return total
  }

  /// Lift (or an interruption that keeps the work): the ring goes, and what was erased becomes one undo step.
  private func finish() {
    guard let s = session else { return }
    session = nil
    environment.cursor.hide()
    guard !s.steps.isEmpty else { return }
    environment.commands.perform(EraseCommand(steps: Self.undoSteps(of: s, store: environment.store)))
  }

  /// One step per page (the gesture's edits on it folded into one), so undo and redo cost one pass over each page however long
  /// the gesture was; a page whose edits cannot be folded keeps them one by one. Pages are independent, so their order is free.
  private static func undoSteps(of s: Session, store: StrokeStore) -> [EraseCommand.Step] {
    var out: [EraseCommand.Step] = []
    for composer in s.composers {
      if let page = store.strokes(on: composer.page), let folded = composer.composed(on: page) {
        if !folded.isEmpty { out.append(EraseCommand.Step(page: composer.page, edit: folded)) }
      } else {
        out += s.steps.filter { $0.page == composer.page }
      }
    }
    return out
  }
}

extension Rect {
  /// The same rectangle moved by `offset`.
  func offset(by offset: Vec2) -> Rect { Rect(origin: origin + offset, size: size) }
}
