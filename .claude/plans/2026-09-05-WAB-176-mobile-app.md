---
id: WAB-176
date: 2026-09-05
primitives: [mobile-graph-screen, shared-graph-wrapper, entity-navigation]
builds_on: [WAB-8, WAB-9, WAB-120, local-first-notes-sync]
gotchas:
  - "The shared graph package already ships a React Native WebView wrapper, but WAB-8 deliberately left the mobile screen and route for a follow-up."
  - "Graph node IDs are typed keys (`type:id`), not raw entity IDs; navigation must decode the type and ignore unsupported dangling entities."
  - "Mobile HNotes are now the local-first single writer despite the ticket's older view-only wording; preserve the newer architecture decision."
---

# WAB-176 — mobile app

Linear: https://linear.app/wabarurse/issue/WAB-176/mobile-app
Branch: `feature/WAB-176-b`

## Context

The Expo app already supports viewing and creating notes, handwritten notes, todos, events, and
habits. Notes and HNotes use their shared local-first engines, while the remaining entities use the
same backend API as desktop. The outstanding desktop-parity gap named by the ticket is the graph:
the shared cross-platform graph renderer exists, but mobile has no screen or tab that mounts it.

## Acceptance criteria

1. Mobile exposes a Graph tab alongside the existing feature tabs.
2. The graph includes notes, HNotes, todos, events, and habits, including unlinked entities.
3. Existing links render as edges; dangling link endpoints remain visible as safe placeholders.
4. Users can search graph labels and tap a supported node to open its detail screen.
5. Users can create and rename multiple graph views; their names persist on device.
6. The implementation mounts the existing shared `@graph` component and does not fork graph
   rendering or note editing behavior into mobile-only copies.

## Plan

1. Add a platform-neutral mobile graph-data helper with typed node keys, degree-derived node size,
   dangling endpoint handling, and supported-route decoding.
2. Add the Expo Router Graph tab, composing all existing entity/link hooks into the shared graph.
3. Add focused tests for unlinked entities, edges, placeholders, and node navigation targets.
4. Run the repository verification loop plus mobile typecheck and all standalone compose stacks.
5. Commit, push, and post the implementation/verification summary to Linear; do not open a PR per
   the candidate-runner override.

## Outcome

- Added a Graph tab that composes notes, HNotes, todos, events, habits, and links into the shared
  React Native graph wrapper. Unlinked entities stay visible, stale endpoints get placeholders,
  connected nodes carry more visual weight, search flows into the shared renderer, and node taps
  open the corresponding mobile detail route.
- Added locally persistent named graph views using Expo SQLite's existing key-value store, matching
  the desktop create/rename behavior without a new dependency.
- Fixed the mobile Babel mappings for shared graph subpaths; this also repairs the existing mobile
  LinkPicker's runtime import of the degree helper. Updated `StyleSheet.absoluteFillObject` to the
  React Native 0.85-compatible `StyleSheet.absoluteFill`, making mobile typecheck clean.
- Added five pure tests covering isolated/linked entities, dangling endpoints, typed navigation,
  and defensive saved-graph parsing.
- Green: mobile typecheck; native iOS Expo/Metro export; root typecheck; Vitest (5 files / 53 tests);
  Playwright (5/5); Go vet/tests; standalone local backend compose; standalone base backend compose;
  dev compose. Both backend stacks returned a healthy API response; dev Postgres executed `SELECT
  1` and MinIO passed its live endpoint.
- Not run on a physical iOS device because this checkout has no agent-runnable mobile UI proxy.
  The repository-wide mobile lint command still reaches pre-existing React ref-rule errors in
  `NoteEmbedViews.tsx`; every new/edited graph file passes targeted ESLint.
