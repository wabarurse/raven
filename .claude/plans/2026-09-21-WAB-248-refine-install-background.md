---
id: WAB-248
date: 2026-09-21
primitives: [local-llm-webgpu, svelte-shared-ui, platform-bridge]
builds_on: [WAB-248 (2026-09-21 refine button, #56)]
gotchas:
  - "Naming the note's title in the prompt made Gemma 2 2B echo the note back under a `## <title>` heading, unedited and lowercase, every run. That is the 'it didn't format anything' report. The title stays out of the prompt; cleanModelOutput still strips a heading that repeats it."
  - "An echo passes naive checks: it has a heading (structure) and keeps 100% of the words (coverage). `copiedShare` (share of the original's 6-word runs found verbatim, casing and typos included) catches it and triggers the retry."
  - "Stricter or few-shot prompts made the 2B model drop details or skip headings (bench: brain-dump samples, Chrome + WebKit). Keep the simple prompt; fix the rest deterministically (polishMarkdown) and with one retry at a higher temperature, keeping the better answer."
  - "RefineManager.run mirrors install progress onto the job via subscribe; the listener must react only to MODEL changes, or its own job update re-enters it (stack overflow)."
  - "The first-run dialog renders at the app root, outside .knowledge-app, so the --workspace-* palette is undefined there: .refine-setup carries its own copy or the dialog is see-through."
  - "Headless runs (e2e) skip the first-run prompt (v1: preload exposes window.twozeroHeadless from `--twozero-headless`; v2: AppConfig.headless). A spec forces it with localStorage `twozero.refine.forceOnboarding=1`."
---

# WAB-248 follow-up — install on first launch, Settings, background refines, real formatting

Branch: `Feat/refine-install` (from main after #56)

## Asks
1. The first time TwoZero opens, it asks to install the LLM; the model is also visible in Settings.
2. A refine keeps running in the background when you switch to another note.
3. "It didn't format anything" — it must use headings, bullets and the right markdown elements.

## What changed
- **Formatting (root cause + guards).** Reproduced in the built app with real Gemma: a brain-dump
  note titled "Burnout" came back as `## Burnout` + the original text verbatim. Bench showed the
  title in the prompt causes it (3/3 runs); without it, 6/6 runs were structured. Now:
  title-free prompt · `polishMarkdown` (bold-only or short `Label:` lines above a list → headings,
  `*`/`+` → `-`, stray `# ` title → `##`, empty headings dropped, invented [[links]] unwrapped) ·
  `refineChunk` retries once at temperature 0.6 when the answer has no structure, lost >15% of
  words, or is an echo (`copiedShare` > 0.6), keeping the better-scoring answer. Real-model check
  in the built Electron app: both sample notes came back as headed, bulleted, corrected markdown.
- **Model lifecycle.** `RefineModel` gained `isInstalled()` / `remove()` (WebLLM
  `hasModelInCache` / `deleteModelAllInfoInCache` on the IndexedDB cache) and a temperature option.
  `RefineManager` (shared/notesEngine/src/refine.ts) owns the model status
  (checking/missing/installing/ready/error; concurrent installs share one download) and a queue of
  refine jobs keyed by note, run one at a time; `snapshot` is replaced on every change.
- **First launch.** A dialog ("Install the Refine model", Gemma 2 2B, 1.4 GB, runs on-device) with
  Install / Not now; the download continues if closed ("Continue in background"). Answered once →
  never asked again (`twozero.refine.onboarded`). v1: `components/notes/RefineSetup.tsx` in App;
  v2: `shared/ui/src/components/RefineSetup.svelte` in App, started from `main.ts`
  (`startRefineServices`).
- **Settings → Local AI.** Status line, progress bar, Install / Try again / Remove. v2 adds a
  "Local AI" section (desktop only — mobile has no model); v1 adds a card.
- **Background.** Jobs live in the manager, not the pane: switching notes no longer cancels. The
  note's tab shows a (twinkling) sparkle while refining and a still one when it waits for review;
  a toast says when a refine finished off-screen; coming back shows the review. The review warns
  if the note changed while refining. The ✦ button cancels/closes the note's own refine.

## Verification
- Unit: `refine.test.ts` 20 tests (polish, echo/structure retries, manager install/queue/cancel).
- e2e (v1 + v2, same 3 scenarios): first-run prompt → install → Settings → Remove; refine keeps
  going on another note → tab mark → toast → back → Keep → ⌘Z; unformatted first answer retried.
- Real Gemma in the built Electron app: brain-dump samples formatted (Japan 13 s, Burnout 9 s);
  fresh profile → prompt + "Not installed"; cached profile → no prompt + "Installed".
