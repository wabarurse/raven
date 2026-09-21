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

## Model bake-off and a looser prompt (same day, user feedback)
The user wants readable notes, not a transcript: `##` topics with `###` sub-ideas, paragraphs where
they fit, free rewording, the main ideas kept. Constraint: the model must also fit an iPhone 15
(6 GB RAM, no Apple Intelligence) → ≤ ~2.5 GB at 4-bit.

Bake-off (WebLLM, Chrome, M5 Pro, 3 brain-dump notes × 2 runs, the app's scoring):
| model | GPU mem | kept words | numbers/links lost | s/note | tok/s | notes |
|---|---|---|---|---|---|---|
| Gemma 2 2B | 1.9 GB | 82% | 0 | 3.5 | 53 | faithful, one heading per point |
| Qwen 3.5 2B | 2.2 GB | 79% | 5 | 6.2 | 61 | richest structure, but echoed the note + invented a section, "Lina" |
| Llama 3.2 3B | 2.3 GB | 83% | 0 | 3.7 | 45 | best grouping with the strict prompt |
| Qwen 2.5 3B | 2.5 GB | 75% | 0 | 6.3 | 30 | hallucinated causes and owners |

With a loose prompt ("organize nicely… reword freely") every model invented content (Llama added
Japan travel tips, a budget breakdown, "next steps"). Adding "only use what is in the notes: no
explanations, advice, examples or next steps" fixed Gemma completely (## topic / ### sub-ideas,
every detail kept, nothing added) while Llama still mixed heading levels and wrote "not
mentioned" for things that were. **Decision: stay on Gemma 2 2B** (also the smallest for the
phone) with that prompt. Rewording is welcome now, so the coverage warning/retry threshold
dropped from 0.8/0.85 to 0.6; links, numbers and echo checks are unchanged.

Gotcha: this worktree's HEAD said `refs/heads/Feat/refine-install` but the branch is stored as
`feat/refine-install` (a `feat/` ref dir already existed; macOS is case-insensitive). Once git
packed the refs, the case-sensitive lookup failed and every file showed as newly added. Fix:
`git symbolic-ref HEAD refs/heads/feat/refine-install`. Name branches `feat/…` here.

## Gemma 2B or 9B, chosen in onboarding (same day)
After a second bake-off on a terse structured note ("plays: stats at the top…, for each case…"),
only the 8–9B models kept the nesting; every ≤3B model invented content or mis-nested it. Gemma 2 9B
was the most faithful (3.6–6.3 s/note, 5.2 GB, ~6.4 GB GPU memory). The user wanted Gemma per device:
2B on the iPhone, bigger on laptops — picked in onboarding.

- `REFINE_MODELS` = Gemma 2 2B (1.5 GB, anywhere) and Gemma 2 9B (5.2 GB, needs ≥ 16 GB memory).
  `recommendRefineModel({ memoryGB, phone })`: phones and < 16 GB → 2B, else 9B. The 9B is disabled
  (not hidden) where it cannot run.
- `RefineModel` methods take the spec; the manager holds the chosen `spec` in its snapshot,
  `select(spec)` re-checks install state, and a successful install deletes the other model.
- Memory: v1 preload `window.twozeroMemoryGB` (os.totalmem), v2 `AppConfig.memoryGb` (Rust:
  sysctl hw.memsize / /proc/meminfo). `TWOZERO_MEMORY_GB` overrides both (e2e pins 32).
- Startup choice: saved (`twozero.refine.model`) → a model already on disk (an update must not
  start a surprise 5 GB download) → the recommendation.
- Onboarding and Settings → Local AI show the same card picker (Recommended badge), the download
  button names the model. Verified with the real 9B in the built Electron app: 2.7 min download from
  onboarding, the queued refine then organized "plays" with the right nesting and nothing invented.
