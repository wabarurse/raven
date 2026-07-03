# 2026-07-02 — Hnote gesture / UI fixes

Context: `shared/hnoteEngine` is an Expo native module on **PencilKit** (`PKCanvasView`) +
an RN page manager — NOT a from-scratch UIKit/CoreGraphics app. iOS deployment target 16.4.
Of the original 8 requested items, #1/#4/#6 were already implemented; #3 already existed but
had an *extra* single-finger undo. This plan covers the confirmed decisions + 4 real gaps.

## Decisions (user-confirmed 2026-07-02)
- Undo = **two-finger double-tap ONLY**. Remove the single-finger Ground-level undo.
- Fix **all** remaining gaps: #2 eraser cursor, #5 lasso floating menu, #7 pull-to-add visuals,
  #8 grid drag-select.

1. Remove single-finger undo (`TwozeroHnoteGroundView.swift`)
   1. Delete the `undoTap` recognizer block in `setupScrollView` and the
      `handleFingerDoubleTapUndo` method. Keep the per-page two-finger undo in `HnotePageView`.
2. #2 Eraser cursor overlay (`HnotePageView.swift`)
   1. Promote `eraseStrokes` radius `18` to a stored `eraserRadius` property (single source of truth).
   2. Add a hidden `CAShapeLayer` circle on `eraserOverlay` in `setupEraserOverlay`.
   3. Track it in `handleEraserPan` (.began/.changed show+move inside a no-animation `CATransaction`;
      .ended/.cancelled hide).
3. #5 Lasso floating menu (`HnotePageView.swift`)
   1. Replace the `UIAlertController` action sheet with a horizontal `UIEditMenuInteraction`
      auto-presented above the selection-box center on lasso close (and on box tap).
   2. Menu items: Cut, Copy, Delete(destructive/red), Duplicate, Resize, Color, Take Screenshot, Deselect.
   3. Duplicate = clone selected strokes offset (+20,+20), reselect copies, one undo step.
   4. Color = recolor selected strokes' ink via `PKInk(inkType, color:)`, one undo step.
   5. Resize = show a corner handle on the selection box; drag scales selected strokes about the
      box origin using the existing preview-image + commit-on-end pattern, one undo step.
4. #7 Pull-to-add-page visuals (`TwozeroHnoteGroundView.swift`)
   1. Add a dark footer affordance below the last page, hidden until overscroll.
   2. Drive it from `checkOverscrollCreatePage`'s pull delta vs `overscrollCreatePageThreshold`:
      Phase 1 outline arrow + muted "Pull to Add Page"; Phase 2 filled blue + bright "Release to Add Page".
   3. Page creation on release stays as-is (`onRequestCreatePage`).
5. #8 Grid drag-select (`src/pageManager/PageManagerModal.tsx`)
   1. Capture each cell frame via `onLayout`; wrap grid in a `PanResponder`.
   2. On drag, hit-test finger vs cell frames, toggle each newly-entered cell once (per-drag visited set),
      auto-entering select mode on drag start.

Note: native Swift changes need a full Xcode rebuild + on-device test (see memory-bank "Debugging Native").
