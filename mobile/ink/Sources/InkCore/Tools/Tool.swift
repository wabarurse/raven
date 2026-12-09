import Foundation

/// A tool: what the stylus does to the page. A strategy: the input path hands every tool the same batches
/// (`StylusInputSink`), and the `ToolController` decides which one is listening. The pen is the first; the
/// eraser and the lasso (steps 4 and 5) are two more conformers and change nothing in the input path.
public protocol Tool: StylusInputSink {
  var identifier: String { get }
  /// A stroke or gesture of this tool is in progress.
  var isBusy: Bool { get }
}

public protocol ToolControllerObserver: AnyObject {
  func toolControllerDidSelect(_ controller: ToolController)
}

/// Owns the tools and forwards the stylus to the selected one. It is itself the sink the input layer is wired to.
public final class ToolController: StylusInputSink {
  private var tools: [String: Tool] = [:]
  public private(set) var active: Tool
  public let observers = ObserverList<ToolControllerObserver>()

  public init(tools: [Tool], initial: String) {
    precondition(!tools.isEmpty, "a tool controller needs at least one tool")
    for tool in tools { self.tools[tool.identifier] = tool }
    active = self.tools[initial] ?? tools[0]
  }

  public var identifiers: [String] { tools.keys.sorted() }

  /// Selects a tool; the one that was active finishes what it was doing (a stroke in progress is committed).
  public func select(_ identifier: String) {
    guard let tool = tools[identifier], tool.identifier != active.identifier else { return }
    active.stylusCancelled(.toolChanged)
    active = tool
    observers.notify { $0.toolControllerDidSelect(self) }
  }

  public var isBusy: Bool { active.isBusy }

  public func stylusBegan(_ batch: StylusBatch) { active.stylusBegan(batch) }
  public func stylusMoved(_ batch: StylusBatch) { active.stylusMoved(batch) }
  public func stylusEnded(_ batch: StylusBatch) { active.stylusEnded(batch) }
  public func stylusCancelled(_ reason: InterruptReason) { active.stylusCancelled(reason) }
  public func stylusForceUpdated(estimationIndex: Int, force: Double) { active.stylusForceUpdated(estimationIndex: estimationIndex, force: force) }
}

/// What every tool needs from the notebook: where pages are, the camera at a sample's time, the store,
/// the undo stack and the pen in hand.
public struct ToolEnvironment {
  public var store: StrokeStore
  public var commands: CommandStack
  public var configuration: PenConfigurationStore
  public var layout: () -> NotebookLayout
  public var camera: (TimeInterval) -> Camera

  public init(
    store: StrokeStore, commands: CommandStack, configuration: PenConfigurationStore,
    layout: @escaping () -> NotebookLayout, camera: @escaping (TimeInterval) -> Camera
  ) {
    self.store = store
    self.commands = commands
    self.configuration = configuration
    self.layout = layout
    self.camera = camera
  }
}

/// Factory: the tools of an environment. A later step adds its tool here and nowhere else.
public enum ToolFactory {
  public static func makeTools(_ environment: ToolEnvironment) -> [Tool] {
    [PenTool(environment)]
  }
}
