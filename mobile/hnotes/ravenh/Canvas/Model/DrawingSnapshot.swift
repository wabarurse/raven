import CoreGraphics
import PencilKit

/// A drawing as it was on screen (display coordinates) plus the display
/// transform it was in. Taking one is a value copy; converting it to the
/// stored base (1×) coordinates — a transform of every stroke, milliseconds on
/// a full page — happens only when something needs the base drawing (an undo,
/// a save off the main thread). Pen-up used to do that conversion plus two
/// full serialisations on every stroke: 30–75 ms on a dense page (plan
/// `.claude/plans/2026-11-17-ravenh-goodnotes-feel.md`, finding 1).
struct DrawingSnapshot {
  let drawing: PKDrawing
  /// `HnotePageView.displayScale` and `canvasOrigin` when it was taken.
  let scale: CGFloat
  let origin: CGPoint

  /// display = (base − origin) × scale  ⇒  base = display ÷ scale + origin.
  var base: PKDrawing {
    guard abs(scale - 1) > 0.0001 || origin != .zero else { return drawing }
    let transform = CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)
      .concatenating(CGAffineTransform(translationX: origin.x, y: origin.y))
    return drawing.transformed(using: transform)
  }
}
