---
id: WAB-248
date: 2026-09-21
primitives: [local-llm-webgpu, svelte-shared-ui, platform-bridge]
builds_on: [WAB-238 (desktop v2), WAB-243 (shared/ui + Bridge)]
gotchas:
  - "WebLLM's model cache must be IndexedDB (`cacheBackend: 'indexeddb'`). v1 loads from file:// and v2 from tauri://; the Cache API is not dependable on either. Playwright's throwaway browser context has a tiny storage quota, so a real-model run there stalls or fails in `Cache.add` — use launchPersistentContext (or the real app) to try the model."
  - "Gemma has no system role: the instructions lead the single user turn (`refineMessages`)."
  - "gemma3-1b needs `sliding_window_size: -1` and ignored it through chatOpts; gemma-2-2b-it-q4f16_1 works as-is and is the one model shipped (no picker, by request)."
  - "`$...$` in a note renders as math in the preview AND in the note (strata's mathExtension) — two prices on one line look broken. Pre-existing editor behaviour, not refine's."
  - "In Svelte, a local named `state` shadows the `$state` rune (`Block-scoped variable '$state' used before its declaration`). RefineOverlay.svelte calls it `current`."
  - "desktop/v2's `src/lib/tauriBridge.test.ts` fails to load in a worktree whose node_modules is a symlink (vite `Denied ID …pdf.worker.mjs?raw`). Pre-existing; unrelated."
---

# WAB-248 — Refine button

Linear: https://linear.app/wabarurse/issue/WAB-248/refine-button
Branch: `Feat/refine-button` → main

## Ask
Notes are often a blob of thoughts. A **Refine** button starts a local LLM inside the app that
reformats the note into readable markdown with the same content, fixing spelling and grammar,
with an animation on the page while it works (designed with the mockup skill).

## Design
Six animation variants were mounted on a throwaway gallery (scan beam, ink dissolve, aurora edge,
before/after, terminal log, neural orb); the user picked **C · Aurora edge**: a rotating
rainbow conic-gradient rim + inner glow on the note, the original text shimmering while the model
loads, then the refined markdown streaming into the note's own reading view, then Keep / Discard.

## Approach
- **Model.** Google's Gemma 2 2B (`gemma-2-2b-it-q4f16_1-MLC`) through WebLLM on WebGPU, in a web
  worker inside the renderer — no server, no sidecar. ~1.4 GB downloads from Hugging Face on the
  first refine (~65 s measured), cached in IndexedDB; warm start ~2–5 s, ~56 tok/s decode on
  Apple silicon (a 500-char note refines in ~4 s). The worker is terminated after 10 idle
  minutes to give back ~2 GB of GPU memory. `desktop/src/renderer/src/lib/refine/`.
- **Logic** (`shared/notesEngine/src/refine.ts`, framework-free): the prompt; `segmentForRefine`
  (front matter + fenced code pass through untouched, prose packed into ≤3000-char chunks for
  Gemma's 4k window); `cleanModelOutput` (drops "Here is…", a wrapping fence, a repeated title);
  `refineReport` (links, embeds, URLs, code, tags and numbers that went missing + fuzzy word
  coverage, warns below 80%); `RefineSession` (idle → loading → refining → review | error).
- **UI.** A ✦ button in each pane's navigation bar (+ "Refine note" in note options). The
  overlay covers only that pane's editor; the note is untouched until **Keep**, which is ONE
  editor transaction (⌘Z restores the original). Esc / Discard cancel; ⌘↵ keeps. Leaving the
  note cancels. v1: `components/notes/RefineOverlay.tsx`; shared UI: `RefineOverlay.svelte`;
  both mount `refinePreview.ts` (strata reading view) and `refine.css`.
- **v2 / mobile.** `Bridge.refineModel?` — Tauri supplies the same WebLLM module; mobile does not,
  so the phone has no button (core features only). `@mlc-ai/web-llm` is aliased to
  desktop/v2's node_modules in v2's vite config + tsconfig (not a shared/ui pin: mobile never
  imports it). v2's `--self-test` reports WebGPU in the real webview (optional check).
- **e2e seam.** v1: `window.__TWOZERO_REFINE_MODEL__`; v2 harness: `bridge.refineModel` returns
  it. Specs script a model instead of downloading one.

## Verification
- Real Gemma in the built Electron app (throwaway spec, not committed): download 65 s, refine,
  review "nothing dropped"; warm run: load 5 s, generate 4 s. Screenshots checked.
- `shared/notesEngine/src/refine.test.ts` (11), `desktop/e2e/note-refine.spec.ts`,
  `desktop/v2/e2e/note-refine.spec.ts` (inverted once to prove it can fail).
