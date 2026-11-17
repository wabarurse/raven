---
id: fix-mobile-list-demote-hnote-tools-palm
date: 2026-11-17
status: implemented
pr: 126
builds_on: [fix-hnote-gestures-pencilkit-coordination, fix-hnote-infinite-freeform]
---

# Mobile: numbered-list Tab demotion, instant tool switching, Pencil palm rejection (PR #126, merged up to main)

PR #126 was written against #77 (`mobile/`, before `mobile/raven/`, ravenh, the PencilKit gesture
coordination and the infinite canvas). On 2026-11-17 origin/main was merged in (no force push) and
each change was ported by hand onto the current files; git's rename detection had mapped the PR's
`mobile/ios/App/App/Hnote/*` edits onto `mobile/hnotes/ravenh/Canvas/*`, so the merge took main's tree
for everything under `mobile/` and re-applied the PR's intent at the new paths (Capacitor app only —
ravenh's canvas is its own since 2026-11-08 and is not touched).

## 1. Numbered-list Tab demotion (shared editor; both apps)
Unchanged from the PR: `listIndentExtension.ts` (Tab on `1.` demotes to a nested list restarting at 1,
Shift-Tab promotes and renumbers) + `orderedListMarkers.ts` (nested numbered items render `a.` / `i.`
by depth; the source keeps digits), registered in `surface.ts`. Main had not touched these files
since #77; merged cleanly.

## 2. Tool switching without lag (Capacitor)
Still applied on main: `HnoteScreen.svelte` re-sent every page on each tool/colour/width change and
the plugin ran `setPages` (per-page background/template/drawing URL/images) before the new tool took.
- `HnoteScreen.svelte`: pages and ink in separate effects; an ink change sends only
  `{tool, color, strokeWidth}`, chained on `canvasReady` like main's other updates.
- `TwozeroHnoteGroundView.setTool/setColor/setStrokeWidth`: skip a value that did not change.
  (`HnotePageView.setTool` already had this guard on main; colour/width did not.)
- `HnotePageView.deselectAllImages`: re-stack only a layer that is selected / above the canvas.
- e2e: `hnotes.spec.ts` "tool switches send only the ink…" (fails on main).

## 3. Palm rejection while the Pencil is down (Capacitor)
Main's model (2026-11-07 PencilKit coordination): document pan/pinch wait for PencilKit's drawing
recognizer and are refused during a stroke; decisions keyed on `UITouch.type` + PencilKit state only.
Kept as is. The PR's `isEnabled = false` on the scroll view's pan/pinch while the Pencil touches was
NOT ported (overlaps main's arbitration; a second mechanism on the same recognizers).
What still adds value and was ported:
- Native: `HnoteTouchTypeWatcher` (main's passive recognizer) now also tracks Pencil contact
  (`requiresExclusiveTouchType = false`, so a palm landing first does not hide the Pencil) instead of
  the PR's separate `PencilContactRecognizer`. While the Pencil is down the page's finger shortcuts are
  off: two-finger undo double-tap, one-finger paste long-press, two-finger page-delete long-press
  (main only guarded paste, by `isInkingInProgress`). Pages created mid-contact adopt it.
- `pencilContact` event → web `penPriority.ts` palm guard on the notebook screen (toolbar taps,
  long-press menus, selection, pinch ignored while the Pencil is down); `longPress.ts` ignores palm /
  multi-touch presses; `mobile.css` no selection/callout on the notebook screen.
- Tests: `pencilGuardSelfTest` pencil-contact checks; XCUITest
  `testPalmWhilePencilDownIsIgnored` (UI-test "hold pencil" hook, 8 s): two-finger double-tap,
  two-finger long-press and a toolbar tap do nothing while held, and all three work once it lifts
  (inverted once: fails when the pages ignore contact). `MultiTouch` gained `landsAt`,
  `twoFingerTaps`, `twoFingerHold`. Readout shows `pencil=` and `tool=`.
