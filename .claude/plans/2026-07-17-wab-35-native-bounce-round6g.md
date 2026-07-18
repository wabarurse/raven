# WAB-35 Round 6g — restore the native rubber-band, keep only the true fixes

## Context

Round 6f finally produced a **confirmed-fresh on-device test** (the marker printed), with two results:

1. **The ink-lag glitch is gone.** First real validation of the branch — every earlier "still glitching" report was against a stale July-3 binary (Xcode builds the main checkout, which sat on `main` while fixes landed in the worktree).
2. **The user rejects the side effect**: when zoomed there's now a hard boundary at page edges — no rubber-band. That boundary is the deliberate 6c/6e/6f design ("when zoomed, forbid overscroll so nothing can snap back"). The user wants the bounce back.

Why it's safe to restore: UIScrollView's rubber-band/deceleration is **not** a render-server Core Animation — UIKit drives `bounds.origin` per-frame on the main thread (why `scrollViewDidScroll` fires throughout a bounce; Lobanov's scrolling-mechanics write-ups). That is the **same mechanism as finger tracking, which is confirmed smooth on device**. The original glitch was therefore almost certainly never the bounce itself but the two bugs riding on it, both already fixed on this branch:

- `updateContentInsetForCentering` mutating `contentInset` mid-spring (instant offset shove) — fixed round 6b (deferral guard).
- Our own `UIView.animate` easing `contentOffset` (a true CA animation, the kind Metal-backed ink genuinely lags behind) — removed round 6e (instant bake settle).

So round 6g reverts the overscroll bans (which were belt-and-suspenders) and keeps the true fixes. Fallback if any lag reappears on a marker-confirmed build: replace UIKit's spring with a CADisplayLink-driven one (identical per-frame mechanism to finger motion) — we would NOT re-ban overscroll.

All changes in `shared/hnoteEngine/ios/TwozeroHnoteGroundView.swift`.

## Plan

1. Remove the overscroll bans (restores rubber-band feel at every zoom)
   1. Delete `updateBounceForZoom()` and its call in `bakeZoomIntoLayout` — `setupScrollView` already sets `scrollView.bounces = true`, which now simply stays true. One-finger edge rubber-band returns.
   2. Delete `clampOffsetWhileZoomed()` and its call in `scrollViewDidScroll` — removes the hard boundary; drag/pinch overscroll can exist again and UIKit springs it back per-frame.
   3. Delete the `scrollViewWillEndDragging(withVelocity:targetContentOffset:)` override — restores the momentum bounce.
   4. In `bakeZoomIntoLayout`'s early-return branch (pure two-finger pan / pinch at a bound), remove the 6f instant clamp — UIKit's zoom machinery springs the overscroll back naturally (same per-frame mechanism).
2. Keep the true fixes (no behavior change)
   1. 6b inset-deferral guard in `updateContentInsetForCentering` — plus one hardening: extend the guard condition to `scrollView.isDragging || scrollView.isDecelerating || scrollView.isZoomBouncing` so a zoom-machinery spring can't be shoved mid-flight either.
   2. 6e instant (non-animated) bake settle — the bake still clamps to `settled` in one hidden frame under the sharpen cover; no `UIView.animate` on `contentOffset` anywhere, ever.
   3. 6f `scrollToPage` non-animated while zoomed (page-manager jump — conservative, unrelated to feel).
3. Accepted side effect (restores pre-WAB-35 behavior): with bounce alive at all zooms, pull-to-add-page (bottom overscroll ≥120 screen-pt + release) becomes reachable while zoomed again, as it originally was. `checkOverscrollCreatePage` needs no change.
4. Comment/marker hygiene
   1. Update comments that describe the now-removed "no overscroll when zoomed" doctrine (in `scrollViewDidScroll`, the bake, and the deleted functions' call sites) to the new stance: overscroll and its per-frame native spring are allowed; only CA-animated offset changes are forbidden.
   2. Bump the build marker → `NSLog("HNOTE_DBG WAB35 native-bounce build loaded (2026-07-17)")`.
5. Verify, document, ship
   1. `xcrun swiftc -parse shared/hnoteEngine/ios/TwozeroHnoteGroundView.swift` (only off-device check possible).
   2. Append a Round-6g entry to `.claude/memory-bank.md` (first real device test = glitch-free; boundary feel rejected; native bounce restored on the per-frame-mechanism evidence; CADisplayLink spring documented as the fallback). Also commits the still-pending memory-bank edits from the interrupted turn (main-checkout-vs-worktree build gotcha bullet + 6f addendum).
   3. Copy this plan to `.claude/plans/2026-07-17-wab-35-native-bounce-round6g.md`, commit on `feature/WAB-35`, push (PR #10), append **Branch Log — update 9** to Linear WAB-35.

## Verification (on device)

1. In the MAIN checkout: `git fetch origin && git checkout --detach origin/feature/WAB-35`, then Xcode ⇧⌘K → run.
2. Gate: console prints `HNOTE_DBG WAB35 native-bounce build loaded (2026-07-17)` on opening an hnote.
3. Zoomed in: one-finger pan past each edge → rubber-band + spring back, ink locked to the page throughout (the critical test). Repeat with a two-finger pan, and with a hard flick (momentum bounce).
4. Pinch in/out incl. ending overscrolled → seamless sharpen, no lag.
5. 1×: bounce + pull-to-add unchanged; zoomed pull-to-add now also possible (expected).
6. If ANY ink lag reappears anywhere in step 3–4: report which gesture — the fallback is a CADisplayLink-driven spring for that path, not a return to hard edges.
