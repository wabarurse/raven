#if canImport(UIKit)
import UIKit
import InkCore
import InkRender

/// One kind of work for the moments when nothing moves (a Command-like object: the scheduler knows only this).
protocol IdleTask {
  /// Does one small piece of work, if there is any; true if it did (the scheduler asks again after a main-queue hop, so a touch is
  /// never queued behind more than one piece).
  func runOnce() -> Bool
}

/// Runs idle tasks one piece per main-queue turn while the notebook is at rest, in priority order. It draws nothing and wakes nothing:
/// an idle notebook stays at 0 frames. `schedule()` is cheap and coalescing (the render coordinator calls it each time the display
/// link goes to sleep).
final class IdleWork {
  private let tasks: [IdleTask]
  private let isAtRest: () -> Bool
  private var running = false

  init(tasks: [IdleTask], isAtRest: @escaping () -> Bool) {
    self.tasks = tasks
    self.isAtRest = isAtRest
  }

  func schedule() {
    guard !running else { return }
    running = true
    DispatchQueue.main.async { [weak self] in self?.step() }
  }

  private func step() {
    guard isAtRest() else { running = false; return }
    for task in tasks where task.runOnce() {
      DispatchQueue.main.async { [weak self] in self?.step() }
      return
    }
    running = false
  }
}

/// The buffers of the pages just outside the view, built before they scroll in.
struct NeighbourPrefetchTask: IdleTask {
  let renderer: NotebookRenderer
  let session: NotebookSession

  func runOnce() -> Bool { renderer.prepareNeighbours(scene: session.scene, camera: session.movement.camera) }
}

/// The selection layer's instances for a selection just made (so that the first frame of a drag is a hide and a draw call).
struct SelectionLayerTask: IdleTask {
  let renderer: NotebookRenderer

  func runOnce() -> Bool { renderer.prepareSelectionLayer() }
}

/// One page's dead instances (strokes erased or cut) freed: a rewrite of one page's buffer that changes no pixel, never done
/// inside a frame the user is watching and never while a tool is working.
struct CompactionTask: IdleTask {
  let renderer: NotebookRenderer
  let tools: ToolController

  func runOnce() -> Bool { !tools.isBusy && renderer.compactWhenIdle() }
}

/// The spatial grid of one page in view that has strokes and no grid yet: the eraser's and the lasso's first touch on a page finds
/// its candidates through the grid, and building it then would cost the first frame of the gesture.
struct GridBuildTask: IdleTask {
  let strokes: StrokeStore
  let session: NotebookSession

  func runOnce() -> Bool {
    for frame in session.layout.visibleFrames(in: session.movement.camera.visibleRect) {
      guard strokes.isLoaded(frame.id), let page = strokes.strokes(on: frame.id), page.count > 0 else { continue }
      if page.prepareGrid(pageSize: frame.rect.size) { return true }
    }
    return false
  }
}
#endif
