import CoreGraphics
import PencilKit

/// A drawing as it stood at one moment (a value copy, O(1)): what an undo entry
/// keeps. A page's `PKDrawing` is always in page (canvas-space) coordinates —
/// the canvas owns the zoom (`HnotePageView.setViewport`) — so what is on the
/// canvas IS what is stored; there is no display-to-base conversion any more
/// (before the zoom moved into PencilKit, converting a snapshot on every pen-up
/// cost 30–75 ms on a dense page, plan `2026-11-17-ravenh-goodnotes-feel.md`,
/// finding 1). `base` stays as the name the save and undo paths read.
struct DrawingSnapshot {
  let drawing: PKDrawing

  var base: PKDrawing { drawing }
}
