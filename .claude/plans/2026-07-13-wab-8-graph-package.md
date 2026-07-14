# WAB-8 — Unified `<Graph>` package (WebView architecture)

> On approval, this file is copied to `./.claude/plans/2026-07-13-wab-8-graph-package.md` before implementation (per repo convention).

## Context

WAB-8 ("links") asks for an Obsidian-style force-directed **graph view** that becomes the primary navigation surface: notes/hnotes are nodes, the existing `links` table (edges) connects them, and you find a document by searching the graph. The app ships two clients — Electron desktop (DOM/React 19) and Expo/React Native mobile (bare, RN 0.85, `react-native-webview` **already installed**). A force-graph canvas library (`react-force-graph-2d`) only runs in a web/DOM environment, so we adopt a **WebView architecture**: write the graph once as a web component, render it directly in Electron, and load it inside `react-native-webview` on mobile through a `postMessage` bridge.

This PR delivers the **shared `graph` package + both platform wrappers + resolver wiring + deps** only — no app screen/route yet (that comes in a follow-up). Node types are `note | hnote` now, but the design stays open to `event | task | habit` (idea.md's broader vision).

This mirrors the established shared-package pattern (`shared/notesEngine`, `shared/hnoteEngine`): a framework-agnostic `src/`, a `.tsx`/`.native.tsx` split that Metro auto-swaps and Vite/desktop-tsconfig excludes, resolved via Vite alias + `tsconfig.web.json` paths (desktop) and Metro `watchFolders` + Babel `module-resolver` + `extraNodeModules` (mobile).

## Architecture

```
shared/graph/
  package.json              # name:"graph", main:"src/index.ts"; build-only devDeps
  build/bundle.mjs          # esbuild: bundles webEntry → 1 JS → wraps in HTML → writes generated/graphHtml.ts
  src/
    types.ts                # GraphNode, GraphLink, GraphProps, NodeType, bridge message types
    core/
      symbols.ts            # NODE_SYMBOLS registry: { note, hnote } → {color, shape}; extensible map
      ForceGraph.tsx        # THE core web graph: react-force-graph-2d + physics + hover-dim + search
      webEntry.tsx          # browser entry for the WebView: mounts ForceGraph, wires postMessage bridge
    generated/
      graphHtml.ts          # GENERATED, committed: export const GRAPH_HTML = '<self-contained html>'
    Graph.tsx               # Electron/web wrapper: renders <ForceGraph {...props}/> directly
    Graph.native.tsx        # RN wrapper: <WebView source={{html:GRAPH_HTML}}> + bridge (props in / onNodeClick out)
    index.ts                # export { Graph }  (Metro swaps Graph.native; Vite/tsc use Graph.tsx)
```

**Why this split works:** the RN wrapper imports only `react-native-webview` + the generated HTML **string** — it never imports `react-force-graph-2d`, so Metro stays clean and the heavy graph lib is confined to (a) desktop runtime and (b) the build-time bundle. The Electron wrapper and the WebView bundle both consume the same `core/ForceGraph.tsx`, so behavior can't drift.

## Interface (from WAB-8 spec)

- `GraphNode`: `id, label, type: NodeType, val` — `NodeType = 'note' | 'hnote' | (string & {})` (open union → future types).
- `GraphLink`: `source, target`.
- `GraphProps`: `nodes, links, searchQuery?, onNodeClick?`.
- **Hover focus**: highlight hovered node + 1st-degree neighbors; dim everything else to `0.2` opacity.
- **Search**: if `searchQuery` set, match node labels (case-insensitive substring), dim non-matches; **search overrides hover**.
- **Physics**: draggable nodes pin `fx/fy` on drag-end; strong `d3Force('charge')` repel; `d3Force('center')` to stop drift.

## Implementation steps

1. **Create `shared/graph/package.json`**
   1. `{ "name": "graph", "private": true, "main": "src/index.ts", "scripts": { "build:html": "node build/bundle.mjs" }, "devDependencies": { "esbuild": "...", "react-force-graph-2d": "...", "react": "^19", "react-dom": "^19" } }`. These devDeps are **build-only** (produce `graphHtml.ts`); runtime RN never needs them.
2. **`src/types.ts` + `src/core/symbols.ts`**
   1. Shared types and the `NODE_SYMBOLS` registry (note = one color/shape, hnote = another). New entity types are one map entry each → satisfies the "scalable" requirement.
3. **`src/core/ForceGraph.tsx`** — the real work
   1. Wrap `react-force-graph-2d`. Build a neighbor adjacency map from `links` (memoized). Track `hoverNode` state.
   2. `nodeCanvasObject` draws the symbol per `NODE_SYMBOLS[type]` + label; compute per-node/link opacity: search-match → hover-neighbor → default (search wins).
   3. `onNodeDragEnd` sets `node.fx/fy`; configure `d3Force('charge').strength(-strong)` and center force in an effect on the graph ref.
   4. Props: `nodes, links, searchQuery, onNodeClick`, plus optional `width/height`.
4. **`src/core/webEntry.tsx`** — WebView browser entry
   1. `createRoot` mounts `<ForceGraph/>`; state fed by `window.addEventListener('message')` (RN → web props); `onNodeClick` → `window.ReactNativeWebView.postMessage(JSON.stringify({type:'nodeClick', id}))`.
   2. Post a `{type:'ready'}` message on mount so the native side flushes initial props.
5. **`build/bundle.mjs`** — esbuild bundler
   1. `esbuild.build({ entryPoints:['src/core/webEntry.tsx'], bundle:true, format:'iife', minify:true, write:false, loader:{'.js':'jsx'} })`, read `outputFiles[0].text`, wrap in a minimal `<html><body><div id=root></div><script>…</script></html>`, and write `src/generated/graphHtml.ts` as `export const GRAPH_HTML = ${JSON.stringify(html)}`. Fully self-contained (no CDN) → works offline in the WebView.
6. **`src/Graph.tsx`** (web) — `export function Graph(props){ return <ForceGraph {...props}/> }`.
7. **`src/Graph.native.tsx`** (native) — `<WebView source={{ html: GRAPH_HTML }} onMessage={…} ref>`; on `ready`/prop-change `injectJavaScript`/`postMessage` the `{nodes,links,searchQuery}`; parse `nodeClick` messages → `props.onNodeClick`. `originWhitelist={['*']}`.
8. **`src/index.ts`** — `export { Graph } from './Graph'`; re-export types. Metro picks `Graph.native.tsx`; Vite/desktop-tsc pick `Graph.tsx`.
9. **Desktop wiring** (`desktop/electron.vite.config.ts`, `desktop/tsconfig.web.json`)
   1. Vite `resolve.alias`: add `'@graph' → ../shared/graph/src`; pin `'react-force-graph-2d'` and `'react-dom'` to `desktop/node_modules`.
   2. `tsconfig.web.json`: add `../shared/graph/src/**/*` to `include`; add `@graph`/`@graph/*` to `paths`; **exclude** `../shared/graph/src/Graph.native.tsx` (imports `react-native-webview`) — mirrors the existing hnote `.native` excludes.
   3. `npm install react-force-graph-2d --prefix desktop` (runtime, for direct Electron render).
10. **Mobile wiring** (`mobile/metro.config.js`, `mobile/babel.config.js`)
    1. `babel.config.js` module-resolver: add `'@graph': 'graph'`.
    2. `metro.config.js` `extraNodeModules`: add `'react-native-webview'` (already a dep; pin it like the others so the shared file resolves it to mobile's `node_modules`). `watchFolders` already covers `shared/`.
    3. No mobile install needed — `react-native-webview@13.16.1` already present.
11. **Build the HTML asset + typecheck**
    1. `npm install --prefix shared/graph` then `npm run build:html --prefix shared/graph` → generates & commits `graphHtml.ts`.
    2. Desktop: `npm run typecheck --prefix desktop` (or `tsc -p tsconfig.web.json --noEmit`). Mobile: `npx tsc --noEmit` in `mobile/`.

## Files touched

- **New:** `shared/graph/{package.json, build/bundle.mjs, src/types.ts, src/core/{symbols.ts,ForceGraph.tsx,webEntry.tsx}, src/generated/graphHtml.ts, src/Graph.tsx, src/Graph.native.tsx, src/index.ts}`
- **Edited:** `desktop/electron.vite.config.ts`, `desktop/tsconfig.web.json`, `desktop/package.json` (+lock), `mobile/metro.config.js`, `mobile/babel.config.js`
- Replaces the placeholder `shared/graph/idea.md` context (leave the file).

## Verification

- **Build asset:** `npm run build:html --prefix shared/graph` succeeds and `graphHtml.ts` contains a non-trivial inlined `<html>` string (grep for `ForceGraph`/`root`).
- **Desktop typecheck:** `tsc -p desktop/tsconfig.web.json --noEmit` passes with `@graph` resolving and `Graph.native.tsx` excluded.
- **Mobile typecheck:** `tsc --noEmit` in `mobile/` passes; Metro resolves `@graph` and `react-native-webview`.
- **Smoke (manual, post-merge):** temporary `<Graph nodes=[…] links=[…] onNodeClick={…}/>` in a desktop screen renders a draggable force graph; hover dims non-neighbors to 0.2; a `searchQuery` dims non-matches. Mobile: same component inside the WebView emits `onNodeClick` on tap. (Not in this PR — package-only.)

## Skill workflow (create-feature-branch, after approval)

1. `git checkout -b wabarurse/wab-8-links` (Linear's `gitBranchName`).
2. Implement all files above; install deps; build the HTML asset; run both typechecks.
3. `coderabbit review --type uncommitted --exclude-labels "nitpick,style,documentation"` — act only on critical/bug/security/architecture; **stop and report on any rate-limit error** (no retry).
4. Linear: add a **[Branch Log]** comment summarizing changes.
5. `git add -A && git commit -m "feat: implement WAB-8 links"`, `git push -u origin wabarurse/wab-8-links`, `gh pr create --title "WAB-8: links" --body "Closes WAB-8."`.

## Open risk

- `react-force-graph-2d` peer-deps `react`/`react-dom`; the esbuild bundle inlines the package's own React copy for the WebView (isolated) — fine. Desktop shares its single React 19 via the Vite alias pin. If `react-force-graph-2d` pulls a React-18-only peer warning under React 19, resolve with `--legacy-peer-deps` on the desktop install (note it in the branch log if used).
