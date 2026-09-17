---
id: WAB-237
date: 2026-09-17
primitives: [force-graph-physics, shared-platform-agnostic-module, electron-playwright-canvas-probe]
builds_on: [WAB-180, WAB-120, WAB-176]
gotchas:
  - "d3-force's `center` force does not attract anything: it only translates the layout so its centroid sits on the origin (see `d3-force-3d/src/center.js`). Nothing else acts between two components that share no link, so the many-body repel is unopposed and unlinked groups drift until alpha decays. The fix has to add a force, not tune `center`."
  - "d3's many-body repel adds `delta * strength * alpha / distanceSquared` to the velocity, so the push falls off as 1/distance, not 1/distance². Equilibrium with a linear gravity `g·d` therefore sits at `d ≈ sqrt(n·repel/g)` — that is why the gravity constant is so small (`repel/2400`)."
  - "Gravity per *node* is what keeps groups near each other. Pulling each component's *centroid* to the origin (the intuitive reading of the ticket) drags small components straight through the main cluster: measured centroid-gravity layouts overlapped (surface gap -800) while the main cluster swelled from 538 to 742."
  - "`<Graph>` fits the view ONCE per data change, at engine tick 8, and the layout keeps growing afterwards — so a graph that settles larger than the fitted view loses its outer groups off-canvas with no re-fit. The physics fix is what brings them back; the fit policy was left alone deliberately (re-fitting at engine stop would undo a user's zoom 15s after any drag)."
  - "Shared packages carry no tsconfig, so vitest's esbuild fell back to the CLASSIC JSX transform and rendering any `shared/**/*.tsx` in a test died with `React is not defined` (the same trap as the mobile graph bundle, memory-bank line 24). `esbuild: { jsx: 'automatic' }` in `desktop/vitest.config.ts` fixes it for every shared component test."
  - "`L=\"docker compose …\"; $L up` fails under zsh (no word splitting). Run the compose loop under `bash -c`."
---

# WAB-237 — graph groups are so far apart from each other

Linear: https://linear.app/wabarurse/issue/WAB-237/graph-groups-are-so-far-apart-from-each-other
Branch: `feature/WAB-237-a`

## Context
"The distance between disconnected graphs is so big." The graph view runs three forces: the link spring, a
many-body repel (the Repulsion slider, 20–800, default 240) and d3's `center`. `center` is not an attraction —
it recentres the centroid — so two subgraphs with no link between them have *nothing* pulling them together
while every node pushes every other node away. They separate until alpha decays.

Measured on a realistic notes graph (a 25-node hub cluster, three 4-node chains, six unlinked pairs) by
running the real `d3-force-3d` simulation with the app's own parameters:

| | before |
| --- | --- |
| layout extent | 2034 × 2013 |
| hub cluster radius | 538 |
| unlinked pair distance from centre | 1062 (max 1332) |

Because `<Graph>` fits the view once, early (engine tick 8), the layout then outgrows that view: in the built
app at 900×700 the six unlinked pairs — and two hub nodes — ended up **completely off-canvas**, 14 of 31 nodes
invisible. That is what the ticket is looking at.

## Approach
Add the missing force rather than weaken the repel (lowering `repel` would also crush the spacing users tuned).

`shared/graph/src/cohesion.ts` is a new pure, platform-agnostic module: `createCohesionForce(strength)` returns
a d3-compatible force (callable + `initialize`) that pulls every node toward the origin by `distance × strength
× alpha` — equivalent to `forceX(0)` + `forceY(0)`, written by hand so shared code takes no d3 dependency and
the mobile WebView bundle stays self-contained. `cohesionStrength(repel)` ties the gravity to the repel
(`repel / 2400`), which is the whole reason it behaves at every slider position: the distance between groups is
set by the *ratio* of the two forces, so the Repulsion slider now spreads nodes out instead of flinging
unlinked groups off-canvas. `core/ForceGraph.tsx` registers it as `d3Force('cohesion', …)` in the same effect
that already set the charge and center strengths, so desktop and the mobile WebView share it.

Per-node gravity (not per-component) was chosen on measurements: see the third gotcha.

Measured after, same graphs, same parameters:

| graph | extent before → after | unlinked group distance before → after | median nearest-neighbour before → after |
| --- | --- | --- | --- |
| 13 nodes | 1318 → 351 | 660 → 185 | 45 → 40 |
| 34 nodes | 2034 → 608 | 1062 → 300 | 49 → 41 |
| 141 nodes | 4541 → 1210 | 2234 → 598 | 67 → 44 |
| 600 nodes | 8950 → 2453 | 4401 → 1188 | 95 → 56 |

Extent falls 3–4×, groups end up roughly one cluster-radius out instead of two-plus, and node spacing is
essentially unchanged — the force moves groups, it does not crush them.

## Outcome
Shipped:
- `shared/graph/src/cohesion.ts` — new: `createCohesionForce`, `cohesionStrength`, `COHESION_PER_REPEL`, types.
- `shared/graph/src/core/ForceGraph.tsx` — registers the cohesion force next to charge/center; repel read once.
- `shared/graph/src/index.ts` — exports the new module with the other shared pure helpers.
- `shared/graph/src/generated/graphHtml.ts` — regenerated (`npm run build:mobile-web`) so the mobile WebView
  graph gets the fix too; verified the bundle contains `d3Force("cohesion", …)`.
- `desktop/vitest.config.ts` — `esbuild: { jsx: 'automatic' }` so a shared `.tsx` can be rendered in a test.
- Tests: `shared/graph/src/cohesion.test.ts` (8 tests over the force itself plus a faithful re-implementation
  of d3's integration that shows two unlinked chains settling 136 apart instead of 548, with link length intact),
  `shared/graph/src/core/ForceGraph.test.tsx` (new: mocks `react-force-graph-2d` to read back the registered
  forces — asserts the cohesion force exists, pulls a drifted node toward the origin, and scales 40× between
  repel 20 and 800), `desktop/e2e/graph-disconnected-groups.spec.ts` (new).

Verified in the running app, not just in tests. The e2e spec drives the built Electron app, loads the real
graph bundle at 900×700, sends a hub cluster plus six unlinked pairs over the native bridge, lets the
simulation settle, and recovers every node's *screen* position by instrumenting `CanvasRenderingContext2D`
`arc` + `fillText` (the technique already used by `mobile-web-bundles.spec.ts`). It asserts no node is painted
outside the canvas and that pair spacing survives, and subscribes to `pageerror`.
- Proved it can fail: against a bundle built from the pre-fix source the same spec reports 14 labels off-canvas
  (all six pairs plus two hub nodes); with the fix, 31 of 31 are in view. Screenshots of both runs were read
  side by side — before shows the hub cluster alone in an empty field, after shows the pairs ringing it.
- Full loop green from the repo root: `npm run typecheck` (0 errors), `npm test` (32 files / 426 tests),
  `npm run test:e2e` (39 specs, all executed, no skips), `cd mobile && npm run typecheck`,
  `cd backend && go vet ./... && go test ./...` (vet clean, 5 test packages ok).
- Containers actually run: `backend/docker-compose.local.yml`, `backend/docker-compose.yml` and
  `docker-compose.dev.yml` each built and came up `--wait` healthy under a unique `-p`; both API stacks
  answered `/health` with `{"data":{"status":"ok"}}`, then `down -v --remove-orphans`.

Not proven:
- No physical-device pass. Mobile is covered only through the desktop-hosted WebView bundle spec and
  `mobile/npm run typecheck`; nobody ran this on an iPhone.
- The desktop `GraphScreen` itself was not opened by hand with real linked notes; the graph *renderer* is the
  same module in both paths and is covered by the bundle spec, but no screenshot of the Graph tab in the
  desktop shell is attached.
- The fit policy is untouched, so a graph large enough to still settle past its fitted view can keep outer
  groups out of sight until the user hits Recenter. The 3–4× reduction moves that threshold a long way out,
  but only the 31-node case above was checked on a real canvas; larger graphs were measured in the simulation
  only.
- No Linear writeback: this run had no Linear connection verified for issue `37005180-977c-4e1a-abd2-4a635f31b5a7`
  in the parallels project, and the snapshot forbids using another account's credentials. This file is the log.
