import CoreGraphics
import PencilKit

/// A drawing as it stood at one moment (a value copy, O(1)): what an undo entry
/// and an autosave keep. The canvas holds the drawing in CONTENT coordinates —
/// the stored (base, canvas-space) drawing translated by the page's anchor
/// (`HnotePageView.canvasAnchor`, zero on a paged notebook; on an infinite canvas
/// it keeps the window inside PencilKit's positive content area). A snapshot
/// remembers the anchor it was taken under, so it converts back to base
/// coordinates correctly even after the page has re-anchored — and only when
/// something asks (an undo, a save off the main thread), never at pen-up.
struct DrawingSnapshot {
  let drawing: PKDrawing
  /// `HnotePageView.canvasAnchor` when it was taken.
  var anchor: CGPoint = .zero

  /// content = base + anchor  ⇒  base = content − anchor. Translation only.
  var base: PKDrawing {
    guard anchor != .zero else { return drawing }
    return drawing.transformed(using: CGAffineTransform(translationX: -anchor.x, y: -anchor.y))
  }
}
