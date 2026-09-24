---
id: WAB-251
date: 2026-09-23
primitives: [chi-router, go-html-rendering, canvas-context-menu, platform-bridge-menu]
builds_on: [WAB-45 (share pages + public toggle), WAB-237, WAB-243]
gotchas:
  - "The whole-graph page is anonymous on purpose (no titles, no ids). A subgraph page CAN name things because its focus must be a public note — but only public notes get a label/href; a private neighbour and an unresolved target stay unnamed dots, so no private title, uuid or link text reaches the browser."
  - "A private focus and an unknown id must answer identically (404, same body), as /share/note does, or the link becomes a probe for which uuids exist."
  - "force-graph suppresses the browser's own context menu as soon as ANY right-click handler is registered. The React renderer therefore passes onNodeRightClick only when the caller supplied one."
  - "react-force-graph resolves hover from a shadow canvas painted per frame: a Playwright right-click must `mouse.move` to the node, wait a frame or two, then click — an immediate click lands before the engine knows what is under the pointer."
  - "v2 names a node only when it has more than one link, so an e2e that needs to find a node by its painted label must give that note two links."
  - "Go raw strings inside a bash heredoc: `\\u003c` in a test's want string is unescaped by the shell. Write the test file with a quoted heredoc, or expect the literal."
  - "desktop/v2 `npm test` in a worktree fails `tauriBridge.test.ts` before any test runs: Vite denies the `pdf.worker.mjs?raw` import that resolves into the MAIN checkout's node_modules through the link-deps symlink. Not caused by ticket code; the other five files (29 tests) pass."
---

# WAB-251 — links for subgraphs

Linear: https://linear.app/wabarurse/issue/WAB-251/links-for-subgraphs
Branch: `Feature/subgraph-urls` → main

## Context
"Right click a node on the graph to show a copy link option which creates a webpage with the
subgraph of that given node." WAB-45 left the web graph global-only ("Focus, depth … stay in the
app"); this is the focus half. The note behind the node is the share token, as for note pages.

## Approach
- **Backend** `GET /share/graph/{id}` (`share/subgraph.go`, `graph_page.go`, `service.go`,
  `handler.go`). `buildLinkGraph` is the edge builder split out of `buildShape` so both pages walk
  the same graph. `buildSubgraph` is a breadth-first cut mirroring `shared/graph/src/model.ts`
  with a focus at the local-graph defaults: nodes within `depth` links, edges walked getting
  there (one end closer than `depth`), focus kept even when unlinked. `?depth=1..5` (default 1,
  clamped) is the desktop Depth slider. The service 404s a private focus exactly like a note page.
  Payload `{focus, depth, nodes:[{label?, href?, missing?}], edges}`: label + href only for public
  notes.
- **Page script** `assets/graph.js` accepts both payloads: labelled nodes get an 11px caption,
  the focus wears a ring, a click that did not drag opens a named node's note page.
- **Contract** `desktop/src/renderer/src/lib/shareLinks.ts` (dependency-free): `shareSubgraphPath/
  Url`, `SUBGRAPH_NOT_PUBLIC`, `LINK_COPIED`, `LINK_COPY_FAILED`. Copy halves: v1
  `lib/copyShareLink.ts` (`navigator.clipboard` + sonner), shared/ui `lib/shareLinks.ts`
  `copySubgraphLink` (`platform().copyText` + toaster). Both refuse a private note with a toast.
- **Graph renderers** `GraphProps.onNodeRightClick(id, event)` in `shared/graph/src/types.ts`,
  wired in `core/ForceGraph.tsx` (only when given) and `shared/ui/.../ForceGraph.svelte`.
- **Screens**. v1 `GraphScreen.tsx`: a small DOM menu (`role="menu"`, `.knowledge-context-menu`
  in workspace.css) at the pointer with one item, **Copy link**; dismissed by any press elsewhere
  or Escape. v2 `GraphScreen.svelte`: the platform's native menu via `platform().contextMenu`,
  the same door "Copy Image" uses. Only `note:` nodes get a menu.

## Outcome
- Backend: `go vet ./...` clean, `go test ./...` green (new `subgraph_test.go`: star at depth 1,
  neighbour links at depth 2, unlinked focus, depth query + clamping, public-only names,
  private == unknown 404, title escaping).
- Root: `npm run typecheck` 0 errors · `npm test` 35 files / 477 tests (new copy-link tests in
  both `shareLinks.test.ts`, right-click wiring in `ForceGraph.test.tsx`).
- v2: svelte-check 0/0. Mobile: svelte-check 0/0.
- Playwright: v1 46/46 (`desktop/e2e/graph-subgraph-link.spec.ts` new: copies for a public
  note, explains for a private one, Escape dismisses; inverted once → failed on the URL).
  v2 53/53 (`desktop/v2/e2e/graph-subgraph-link.spec.ts` new: native menu items recorded by the
  harness, copy through the bridge; inverted once → failed on the menu items).
- Proven live against `docker-compose.local.yml` (`-p wab251`, then `down -v`): three notes
  created over the API, two published; `/share/graph/{public}` is 200 with labels + hrefs for
  the two public notes only and no private title or uuid anywhere in the body; `?depth=2`
  adds the walked neighbour link; `/share/graph/{private}` and an unknown uuid both 404 with a
  byte-identical body; `/share/graph` still 200. The fetched page loaded in headless WebKit
  paints "Open Book" and "Shared Plan" and nothing else, a click on a named node navigates to
  its note page, a drag does not, and the old `{notes, missing, edges}` payload still renders
  label-free with no page errors.

## Not done / deliberate
- Depth is a URL parameter only; the app copies the default-depth link. Groups, tags and
  attachments stay in the app, as before.
- Mobile has no graph, so nothing to copy from there.
