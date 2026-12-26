import Foundation

/// A tool's name: a typed identifier (not a bare string) so a misspelt tool is a compile error. A string literal still converts
/// (`select("pen")`), the named ones are `.pen`, `.eraser` and `.lasso`.
public struct ToolID: Hashable, ExpressibleByStringLiteral, CustomStringConvertible {
  public let rawValue: String
  public init(_ rawValue: String) { self.rawValue = rawValue }
  public init(stringLiteral value: String) { rawValue = value }
  public var description: String { rawValue }

  public static let pen: ToolID = "pen"
  public static let eraser: ToolID = "eraser"
  public static let lasso: ToolID = "lasso"
}

/// A tool: what the stylus does to the page. A strategy: the input path hands every tool the same batches
/// (`StylusInputSink`), and the `ToolController` decides which one is listening. The pen is the first; the
/// eraser and the lasso (steps 4 and 5) are two more conformers and change nothing in the input path.
public protocol Tool: StylusInputSink {
  var identifier: ToolID { get }
  /// A stroke or gesture of this tool is in progress.
  var isBusy: Bool { get }
  /// Whether a finger that lands at `view` (view points) is this tool's even though "draw with Pencil only" is on: the lasso's
  /// selection box and handles are grabbed by one finger, where a finger elsewhere moves the page. Nothing else claims a touch.
  func claimsTouch(atView view: Vec2, time: TimeInterval) -> Bool
}

extension Tool {
  public func claimsTouch(atView view: Vec2, time: TimeInterval) -> Bool { false }
}

/// The Pencil actions the app follows (the system's preferred tap and squeeze actions; the others are the system's own business).
public enum PencilShortcut: Equatable {
  case switchEraser
  case switchPrevious
  case ignore
}

public protocol ToolControllerObserver: AnyObject {
  func toolControllerDidSelect(_ controller: ToolController)
}

/// Owns the tools and forwards the stylus to the selected one. It is itself the sink the input layer is wired to.
public final class ToolController: StylusInputSink {
  private var tools: [ToolID: Tool] = [:]
  public private(set) var active: Tool
  /// The tool that was active before the current one (what a Pencil double-tap switches back to).
  public private(set) var previousIdentifier: ToolID?
  public let observers = ObserverList<ToolControllerObserver>()

  public init(tools: [Tool], initial: ToolID) {
    precondition(!tools.isEmpty, "a tool controller needs at least one tool")
    for tool in tools { self.tools[tool.identifier] = tool }
    active = self.tools[initial] ?? tools[0]
  }

  public var identifiers: [ToolID] { tools.keys.sorted { $0.rawValue < $1.rawValue } }

  /// Selects a tool; the one that was active finishes what it was doing (a stroke in progress is committed).
  public func select(_ identifier: ToolID) {
    guard let tool = tools[identifier], tool.identifier != active.identifier else { return }
    active.stylusCancelled(.toolChanged)
    previousIdentifier = active.identifier
    active = tool
    observers.notify { $0.toolControllerDidSelect(self) }
  }

  /// Goes back to the tool before this one (nothing if there was none).
  public func selectPrevious() {
    if let previous = previousIdentifier { select(previous) }
  }

  /// What the Pencil's double tap or squeeze asks for, as the system's preferred action chose it (the UIKit side maps its
  /// own enum to this one): switch to the eraser and back, switch to the previous tool, or nothing.
  public func perform(_ shortcut: PencilShortcut, eraser: ToolID = .eraser, fallback: ToolID = .pen) {
    guard !isBusy else { return }
    switch shortcut {
    case .switchEraser: toggle(eraser, fallback: fallback)
    case .switchPrevious: selectPrevious()
    case .ignore: break
    }
  }

  /// The Pencil's double tap or squeeze with "switch to eraser": the eraser if another tool is active, else back to the
  /// previous tool (the pen if there is none).
  public func toggle(_ identifier: ToolID, fallback: ToolID) {
    if active.identifier == identifier { select(previousIdentifier.flatMap { $0 == identifier ? nil : $0 } ?? fallback) } else { select(identifier) }
  }

  public var isBusy: Bool { active.isBusy }

  public func claimsTouch(atView view: Vec2, time: TimeInterval) -> Bool { active.claimsTouch(atView: view, time: time) }

  public func stylusBegan(_ batch: StylusBatch) { active.stylusBegan(batch) }
  public func stylusMoved(_ batch: StylusBatch) { active.stylusMoved(batch) }
  public func stylusEnded(_ batch: StylusBatch) { active.stylusEnded(batch) }
  public func stylusCancelled(_ reason: InterruptReason) { active.stylusCancelled(reason) }
  public func stylusForceUpdated(estimationIndex: Int, force: Double) { active.stylusForceUpdated(estimationIndex: estimationIndex, force: force) }
}

/// A selection is the lasso's: only the lasso moves, resizes or menus it, and leaving the lasso drops it. So a selection that appears while
/// another tool is in hand (a paste or a duplicate puts the copy straight in as the selection) brings the lasso into hand, and the next touch
/// on it drags it instead of drawing, erasing or moving the page. (A selection the lasso made itself finds it in hand already.)
extension ToolController: SelectionObserver {
  /// From now on a selection of `state` puts the lasso in hand. Weakly held by `state`: keep the controller as long as the notebook is open.
  public func keepLassoInHand(whileSelecting state: SelectionState) { state.observers.add(self) }

  public func selectionDidChange(_ state: SelectionState) {
    guard state.selection != nil, active.identifier != .lasso else { return }
    select(.lasso)
  }
}

/// What every tool needs from the notebook: where pages are, the camera at a sample's time, the store,
/// the undo stack, the pen and the eraser in hand, and what a tool shows on the page (the eraser's ring).
public struct ToolEnvironment {
  public var store: StrokeStore
  public var commands: CommandStack
  public var configuration: PenConfigurationStore
  public var layout: () -> NotebookLayout
  public var camera: (TimeInterval) -> Camera
  public var eraser: EraserConfigurationStore
  public var cursor: ToolCursor
  public var eraserStatistics: EraserStatistics
  /// The lasso's selection: its state (which the renderer, the menu and the HUD observe) and what it does to the notebook.
  public var selection: SelectionController
  /// Runs `work` on the main queue after `delay` seconds: how a tool acts on a deadline with no event and no frame (the eraser
  /// releases a resting finger's erase at 0.15 s). The app uses the main queue; a test passes its own clock.
  public var schedule: (_ delay: TimeInterval, _ work: @escaping () -> Void) -> Void = { delay, work in
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  public init(
    store: StrokeStore, commands: CommandStack, configuration: PenConfigurationStore,
    layout: @escaping () -> NotebookLayout, camera: @escaping (TimeInterval) -> Camera,
    eraser: EraserConfigurationStore = EraserConfigurationStore(), cursor: ToolCursor = ToolCursor(),
    eraserStatistics: EraserStatistics = EraserStatistics(), selection: SelectionController? = nil
  ) {
    self.store = store
    self.commands = commands
    self.configuration = configuration
    self.layout = layout
    self.camera = camera
    self.eraser = eraser
    self.cursor = cursor
    self.eraserStatistics = eraserStatistics
    self.selection = selection ?? SelectionController(store: store, commands: commands, layout: layout)
  }
}

/// Factory: the tools of an environment (the pen, the eraser, the lasso). A later step adds its tool here and nowhere else.
public enum ToolFactory {
  public static func makeTools(_ environment: ToolEnvironment) -> [Tool] {
    [PenTool(environment), EraserTool(environment), LassoTool(environment)]
  }
}
