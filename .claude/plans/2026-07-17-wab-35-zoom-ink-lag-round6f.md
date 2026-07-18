# WAB-35 Round 6f — close the two-finger (pinch-path) overscroll hole behind the zoom ink-lag glitch

## Context

The hnote canvas glitch — zoom in, pan to the edge, release, and during the snap-back the ink lags a frame behind the page — has survived six fix rounds. Round 6e's doctrine ("when zoomed, no automatic content motion may exist; only finger-tracked motion, which is confirmed smooth") is correct, but two new facts show why the glitch persists:

1. **The user's last device test ran a stale binary** — the `HNOTE_DBG WAB35 no-auto-slide build loaded` marker never printed, so commit `1a9623e` (6e) has never actually been tested.
2. **The failing pan is two-fingered** (user confirmed). 6e only sealed the *pan-gesture* path (`bounces=false`, momentum-target clamp, instant zoom-settle). UIScrollView's **pinch/zoom machinery ignores `bounces`**: during any two-finger gesture the content can be dragged past its valid edges, and on release UIKit animates the offset back into range by itself (zoom-bounce machinery, cf. `isZoomBouncing`). Worse, `bakeZoomIntoLayout` (`shared/hnoteEngine/ios/TwozeroHnoteGroundView.swift:517`) **early-returns without clamping** when the gesture ends with ~no net scale change — which is exactly what a pure two-finger pan is. Result: a bare, uncovered, UIKit-animated snap-back of the zoom-enlarged `PKCanvasView`, whose Metal-backed ink re-tiles a frame behind (PencilKit's `CAMetalLayer` presents out-of-band with CA transactions — the canonical `presentsWithTransaction=false` lag). This path was never touched in any round.

Fix direction (user delegated: "whatever works and feels most natural"): stay in fully-supported API territory — **prevent overscroll from ever existing during two-finger gestures while zoomed**, via synchronous per-frame clamping (per-frame main-thread offset writes are exactly how finger-tracking works, which is confirmed lag-free). No PencilKit private-internals experiments this round. Edges feel uniformly firm when zoomed (matching the existing one-finger behavior); 1× behavior (bounce, pull-to-add-page) is untouched.

All changes are in `shared/hnoteEngine/ios/TwozeroHnoteGroundView.swift`.

## Plan

1. Per-frame offset clamp while zoomed (the core fix)
   1. New private `clampOffsetWhileZoomed()`, called first in `scrollViewDidScroll` (before `updateActivePageIfNeeded`/`checkOverscrollCreatePage`).
   2. Gate: `!isBakingZoom && abs(committedZoom - 1) >= 0.02` (same zoom tolerance as `updateBounceForZoom`; at ~1× nothing changes — pull-to-add and the smooth 1× bounce stay).
   3. Compute `clampedOffset(scrollView.contentOffset)` (existing helper, `TwozeroHnoteGroundView.swift:628`). During a live pinch (`abs(scrollView.zoomScale - 1) > 0.001`) clamp **only axes where `expectedContentSize()` ≥ viewport** — a smaller-than-viewport axis floats with the pinch anchor (its `contentInset` is stale mid-pinch) and is centered by the bake, unchanged from today.
   4. Write `scrollView.contentOffset` only if it differs by > 0.5pt on either axis (kills float ping-pong; the re-entrant `scrollViewDidScroll` from our own write then no-ops).
   5. Effect: during a two-finger pan/pinch the content tracks fingers until the edge and sticks there — synchronous, main-thread, finger-like, so inherently lag-free. Overscroll never exists, so there is nothing for UIKit to animate back. This also truncates to ≤1 frame any automatic slide from any source not yet imagined (belt-and-suspenders for the whole class).
2. Backstop in the `bakeZoomIntoLayout` early-return path
   1. In the `guard abs(appliedFactor - 1) > 0.0001 else` branch (line 517): when zoomed (`abs(committedZoom - 1) >= 0.02`), if `clampedOffset(current) != current`, set it inside `UIView.performWithoutAnimation` before returning — lands on the valid rest in the same frame, pre-empting UIKit's animated snap-back.
   2. With step 1 active the residual here is ≤ one frame of finger motion (a few points) — imperceptible; this is purely a safety net.
3. Kill the last automatic-slide source: animated `scrollToPage` while zoomed
   1. RN's page-manager jump calls `scrollToPage(index)` with `animated = true` default (`shared/hnoteEngine/src/HnoteEngine.native.tsx:521`). In the Swift `scrollToPage` (line 900), pass `animated: animated && abs(committedZoom - 1) < 0.02` — instant jump when zoomed, animated at ~1× where it's smooth.
4. Bump the stale-build marker
   1. In `setupPullToAddAffordance` (line 197): `NSLog("HNOTE_DBG WAB35 pinch-clamp build loaded (2026-07-17)")` — the previous test ran a stale binary, so this round's verification hinges on confirming THIS string on device.
5. Verify, document, ship (per the `parallels-iterate` skill workflow)
   1. Syntax-check the edited file: `xcrun swiftc -parse shared/hnoteEngine/ios/TwozeroHnoteGroundView.swift` (parse-only — imports aren't resolved; full build is Xcode-only). No other verification is possible off-device.
   2. Copy this plan to `.claude/plans/2026-07-17-wab-35-zoom-ink-lag-round6f.md` (project convention).
   3. Append a Round-6f entry to `.claude/memory-bank.md` (stale-build finding, two-finger confirmation, the pinch-path hole, the per-frame-clamp doctrine).
   4. Commit on `feature/WAB-35`, push (updates PR #10), append **Branch Log — update 8** to Linear WAB-35 with explicit device-verification instructions.

## What is deliberately NOT changed

- No PencilKit private-view traversal / `presentsWithTransaction` experiment — speculative, unverifiable off-device, and a drawing-latency regression risk. Noted as a future option if firm-edge feel isn't enough.
- `bouncesZoom` stays `true`: the over-pinch elastic at zoom bounds is a pure CALayer-transform animation (no re-tiling — the live pinch is confirmed smooth), and step 1 keeps its offset component in range.
- The tiny-`appliedFactor` full bake on wobbly two-finger pans (wasteful but glitch-free) — noted as a follow-up observation, not touched.

## Verification (on device — the only real test)

1. Xcode: Product → Clean Build Folder (⇧⌘K) → build & run on the iPad.
2. Console MUST print `HNOTE_DBG WAB35 pinch-clamp build loaded (2026-07-17)` when opening an hnote — if absent, the binary is stale and the test is void.
3. Zoom in → **two-finger** pan hard into each edge → release: the content should stop firmly at the edge (no overscroll, no snap-back), ink locked to the page throughout.
4. One-finger pan to edges while zoomed: unchanged firm stop. Flick within the page: momentum glide stops at the edge.
5. At 1×: rubber-band bounce and pull-to-add-page still work.
6. Regression pass: pinch in/out (centered and at edges) still sharpens seamlessly; page-manager jump while zoomed lands instantly without glitch.
