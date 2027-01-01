import Foundation

/// "Auto deselect" (the eraser's option, as in Goodnotes): when an erase gesture ends, the tool that was in hand before the eraser comes back
/// (the pen if there was none). A decorator over the `ToolController` the input layer is wired to: everything is forwarded as it comes and
/// only a NORMAL end of a gesture that the eraser was busy with, after the eraser committed its undo step, switches. A cancel (palm rejection,
/// a pinch or pan taking the touch, a tool change) never does, and the tools and the controller know nothing of it.
public final class EraserAutoDeselect: StylusInputSink {
  private let tools: ToolController
  private let eraser: EraserConfigurationStore
  private let fallback: ToolID

  public init(tools: ToolController, eraser: EraserConfigurationStore, fallback: ToolID = .pen) {
    self.tools = tools
    self.eraser = eraser
    self.fallback = fallback
  }

  public func stylusBegan(_ batch: StylusBatch) { tools.stylusBegan(batch) }
  public func stylusMoved(_ batch: StylusBatch) { tools.stylusMoved(batch) }
  public func stylusCancelled(_ reason: InterruptReason) { tools.stylusCancelled(reason) }
  public func stylusForceUpdated(estimationIndex: Int, force: Double) { tools.stylusForceUpdated(estimationIndex: estimationIndex, force: force) }

  public func stylusEnded(_ batch: StylusBatch) {
    let erasing = tools.active.identifier == .eraser && tools.isBusy
    tools.stylusEnded(batch)
    guard erasing, eraser.configuration.autoDeselect, tools.active.identifier == .eraser, !tools.isBusy else { return }
    tools.select(tools.previousIdentifier ?? fallback)
  }
}
