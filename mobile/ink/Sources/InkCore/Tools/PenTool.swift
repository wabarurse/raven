import Foundation
import simd

/// The pen: stylus batches in, a stroke on the page out.
///
/// Pen down on a page starts a stroke that belongs to that page for its whole life (the page is the one under
/// the first sample; a stroke may run off its edge, and the page's own edge clips the ink). Every batch is
/// mapped to page units through the camera of each sample's time and fed to the `StrokeBuilder`; the live stroke in
/// the store is the builder's chain as if the pen lifted now, plus the predicted samples as a provisional tail
/// that the next batch replaces. Pen-up commits the same chain through an `AddStrokeCommand`.
///
/// A stroke interrupted from outside is committed with what it has (it is the user's ink), except one thing: a
/// finger stroke that was only a touch of a few points and a few hundredths of a second when a second finger landed
/// (the first finger of a pinch) is dropped.
public final class PenTool: Tool {
  public let identifier = ToolID.pen
  private let environment: ToolEnvironment

  private final class Active {
    let frame: PageFrame
    let id: StrokeID
    let color: InkColor
    let kind: StylusKind
    let startTime: TimeInterval
    let zoom: Double
    var lastTime: TimeInterval
    var builder: StrokeBuilder

    init(frame: PageFrame, id: StrokeID, color: InkColor, kind: StylusKind, startTime: TimeInterval, zoom: Double, builder: StrokeBuilder) {
      self.frame = frame
      self.id = id
      self.color = color
      self.kind = kind
      self.startTime = startTime
      self.lastTime = startTime
      self.zoom = zoom
      self.builder = builder
    }
  }

  private var active: Active?

  /// A finger stroke shorter than this on the screen (view points) and quicker than this (seconds) is a touch, not writing.
  public static let accidentalTravel = 3.0
  public static let accidentalDuration = 0.15
  /// A stroke may start this far outside a page (page units) and still belong to it.
  public static let edgeSlack = 6.0

  public init(_ environment: ToolEnvironment) { self.environment = environment }

  public var isBusy: Bool { active != nil }

  /// The page and stroke being drawn (tests, the HUD).
  public var activeStrokeID: StrokeID? { active?.id }

  // MARK: StylusInputSink

  public func stylusBegan(_ batch: StylusBatch) {
    if active != nil { commit() }
    guard let first = batch.samples.first else { return }
    let camera = environment.camera(first.time)
    let notebook = camera.notebookPoint(fromView: first.position)
    guard let frame = page(near: notebook) else { return }
    environment.store.ensureLoaded(frame.id)
    let configuration = environment.configuration.configuration
    let builder = StrokeBuilder(settings: StrokeBuilderSettings(configuration: configuration, zoom: camera.zoom))
    active = Active(
      frame: frame, id: environment.store.makeStrokeID(), color: configuration.color, kind: batch.kind,
      startTime: first.time, zoom: camera.zoom, builder: builder)
    feed(batch)
  }

  public func stylusMoved(_ batch: StylusBatch) {
    guard active != nil else { return }
    feed(batch)
  }

  public func stylusEnded(_ batch: StylusBatch) {
    guard let a = active else { return }
    a.builder.append(batch.samples.map { map($0, in: a) })
    if let last = batch.samples.last { a.lastTime = last.time }
    commit()
  }

  public func stylusCancelled(_ reason: InterruptReason) {
    guard let a = active else { return }
    if reason == .secondFinger, a.kind == .finger, isAccidental(a) {
      active = nil
      environment.store.clearLive()
      return
    }
    commit()
  }

  public func stylusForceUpdated(estimationIndex: Int, force: Double) {
    guard let a = active, a.builder.updateForce(estimationIndex: estimationIndex, force: force) else { return }
    publish(a, predicted: [])
  }

  // MARK: Private

  private func feed(_ batch: StylusBatch) {
    guard let a = active else { return }
    a.builder.append(batch.samples.map { map($0, in: a) })
    if let last = batch.samples.last { a.lastTime = last.time }
    publish(a, predicted: batch.predicted.map { map($0, in: a) })
  }

  private func publish(_ a: Active, predicted: [PenSample]) {
    let nodes = predicted.isEmpty ? a.builder.nodes() : a.builder.nodes(adding: predicted)
    guard !nodes.isEmpty else { return }
    environment.store.setLive(page: a.frame.id, id: a.id, color: a.color, nodes: nodes)
  }

  private func map(_ sample: ViewSample, in a: Active) -> PenSample {
    PenSample(sample, camera: environment.camera(sample.time), pageOrigin: a.frame.rect.origin)
  }

  private func commit() {
    guard let a = active else { return }
    active = nil
    let nodes = a.builder.nodes()
    guard !nodes.isEmpty else {
      environment.store.clearLive()
      return
    }
    environment.commands.perform(AddStrokeCommand(stroke: Stroke(id: a.id, color: a.color, nodes: nodes), page: a.frame.id))
  }

  private func isAccidental(_ a: Active) -> Bool {
    a.lastTime - a.startTime < Self.accidentalDuration && a.builder.length * a.zoom < Self.accidentalTravel
  }

  /// The page a point on the notebook belongs to: the one it is on, or within `edgeSlack` of.
  private func page(near p: Vec2) -> PageFrame? {
    let layout = environment.layout()
    let reach = Self.edgeSlack
    let probe = Rect(x: p.x - reach, y: p.y - reach, width: 2 * reach, height: 2 * reach)
    let candidates = layout.visibleFrames(in: probe)
    if let inside = candidates.first(where: { $0.rect.contains(p) }) { return inside }
    return candidates.first { $0.rect.insetBy(dx: -reach, dy: -reach).contains(p) }
  }
}
