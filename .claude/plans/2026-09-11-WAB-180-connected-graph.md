---
id: WAB-180
date: 2026-09-11
primitives: [graph-degree-metrics, mobile-graph-screen, canvas-node-labels]
builds_on: [WAB-120, WAB-176]
gotchas:
  - "The desktop GraphScreen bypasses the shared Graph wrapper; filter its graphData as well as mobile buildEntityGraph."
  - "NoteLinksHeader is no longer mounted by Notes. The Electron test creates a wiki link through the editor, then simulates removal elsewhere through the stub response and reloads."
---

# WAB-180 — graph only shows vertices with degree > 0

Branch: `feature/WAB-180-a`
Linear: https://linear.app/wabarurse/issue/WAB-180/graph-only-shows-vertices-with-degree-0

## Context

The authoritative snapshot supplies only the title: graph vertices must have degree > 0.
Scope is issue `3af1a19e-3275-4ce2-be70-dc66b4a174a2`, project
`6605b267-97a6-4c8f-9035-375a41cdca98`. No additional ticket context or credentials were fetched.
The prior desktop and mobile views explicitly included isolated entities.

## Approach

- Filter desktop `GraphScreen` data and mobile `buildEntityGraph` output using their existing
  undirected degree maps. Both endpoints count, entity types distinguish identical raw IDs,
  and linked placeholders retain their edges. Existing degree-based sizes and labels are preserved.
- Update both empty states to explain that items must be linked to appear. Entity storage,
  link suggestions, graph names, navigation, dependencies, and schema are unchanged.
- Add four desktop component integration tests and extend the mobile data tests for isolated
  entities, no links, pending links, link additions/removals, typed IDs, self-links, and placeholders.
- Extend the existing Electron graph-label test: create three local notes through the UI, show
  the empty Graph, create a wiki link between two notes, verify their canvas labels and the absence
  of the isolated label, simulate remote link removal, reload, and verify the empty graph and
  retained SQLite note. Named-graph persistence coverage remains in place.

## Outcome

- `make link-deps` completed; desktop and mobile typechecks passed with zero errors.
- `npm test`: 18 files / 158 tests passed, no unhandled errors. Before implementation, all seven
  new or changed degree-filter cases failed because isolated nodes were included.
- `npm run build` passed and produced the local unsigned macOS app.
- `npm run test:e2e`: 18 passed, zero skipped. The graph test failed before the fix because an
  unlinked graph still mounted a canvas. After the fix it passed; the isolated-label assertion
  was inverted, observed failing, restored, and passed in the final full suite. No unexpected
  page or console errors were reported by the graph test.
- Inspected screenshots from the built, headless Electron app: two linked labeled nodes, then
  the empty-state guidance after the link was removed from the stub response. Tests used a
  temporary user-data directory and local SQLite; no real notes were modified.
- `(cd backend && go vet ./... && go test ./...)` passed.
- Built and ran `backend/docker-compose.local.yml`, `backend/docker-compose.yml`, the combined
  base/local scoring configuration, and `docker-compose.dev.yml` under unique `wab180a-*`
  project names. Every `up -d --wait` passed. Each backend `/health` returned
  `{"data":{"status":"ok"}}`; PostgreSQL executed `SELECT 1` and MinIO reported ready in all
  four stacks. The dev MinIO HTTP readiness endpoint passed. API/worker logs were inspected;
  all stacks were removed with `down -v --remove-orphans`.
- `git diff --check` passed. AGENTS.md remains a symlink with mode 120000; no `.env` was created.
  Generated TypeScript build-info changes were discarded. No scoring scripts or compose files
  were changed.

Unproven: physical mobile UI, Windows/Linux Electron, signed distribution, production credentials,
Traefik/Dokploy routing, and live Google OAuth. The existing database-gated migration tests were
not enabled with `TEST_DATABASE_URL`; this ticket changes no backend behavior. Link removal in
Electron is simulated in the API stub; the component tests also verify reactive link updates
without remounting.

Linear writeback was not performed because no connection was verified for the supplied issue
UUID and project. This file is the branch log. PR creation is reserved for the runner.
