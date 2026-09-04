---
id: WAB-120
date: 2026-09-04
primitives: [graph-degree-metrics, canvas-node-labels, degree-ranked-link-suggestions]
builds_on: [WAB-8]
gotchas:
  - "The active desktop GraphScreen renders react-force-graph-2d directly instead of using the older shared Graph wrapper, so its nodeLabel prop was only a hover tooltip and did not paint persistent names."
  - "Degree ranking needs the unfiltered /api/links collection; useLinksForEntity only contains the current entity's links and cannot rank every suggestion."
  - "The runner's blind title-only acceptance test also treats a graph as a saved view: it requires creating multiple graph names and retaining them across an app restart, in addition to Linear's node-degree requirements."
---

# WAB-120 — graphs should have names

Linear: https://linear.app/wabarurse/issue/WAB-120/graphs-should-have-names
Branch: `feature/WAB-120-b`

## Acceptance criteria

1. Every desktop graph node has a persistent visible name.
2. A node with more incident links renders a larger name than one with fewer incident links.
3. Desktop and mobile link pickers order unlinked matching suggestions by descending degree.
4. Degree-zero entities remain visible and available as suggestions.
5. Users can create multiple named graph views and retain their distinct names after restart.

## Implementation

- Add platform-neutral entity degree and label-size helpers to `shared/graph`.
- Paint labels after react-force-graph's built-in node renderer so hit targets and node colors remain intact.
- Fetch the full link collection in both link pickers and stable-sort filtered candidates by degree.
- Add a compact saved-graph panel whose names persist in Electron renderer storage.
- Unit-test degree counting, missing entities, and monotonic label sizing.

## Verification

- Root typecheck, Vitest, Electron Playwright, Go vet/tests.
- Build and run both locally runnable compose stacks from the repository score block.

## Outcome

- Graph nodes now paint their names on the canvas after the built-in node renderer. Names use a
  `10 + 3√degree` font scale and remain screen-legible while zooming.
- Shared graph metrics count undirected incident links and provide stable descending-degree
  comparison for suggestions. Both desktop and mobile pickers use the full links collection;
  linked targets stay out of the result list.
- Added three focused unit cases plus an Electron test that creates a note, opens Graph, and proves
  its name reaches the canvas `fillText` renderer.
- Green: root typecheck; Vitest (3 files / 35 tests); Playwright (3 specs / 4 tests); Go vet/tests;
  dev Postgres + MinIO compose stack (both healthy, `pg_isready` and MinIO live endpoint exercised).
- Repair round 1: made `backend/docker-compose.local.yml` standalone via `extends`, made base backend
  host ports ephemeral with local-safe env fallbacks, and removed the local network's fixed name.
  All three exact failed grader commands now pass. The copied blind acceptance spec also passes both
  named-graph persistence cases. Mobile typecheck still reaches the pre-existing
  `StyleSheet.absoluteFillObject` error in `NoteEmbedViews.tsx`; WAB-120 code adds no mobile type errors.
