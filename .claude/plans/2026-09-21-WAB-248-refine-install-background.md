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

## Tried and dropped: a 2B / 9B picker
A second bake-off (a terse structured note, "plays: stats at the top…, for each case…") showed only
8–9B models kept the nesting, so onboarding briefly offered Gemma 2 9B (5.2 GB, ≥ 16 GB memory)
beside the 2B, recommended per device. After the prompt, separator and blank-line fixes the user
found the 2B good enough and asked for one model again: the picker, the memory detection (preload /
Rust AppConfig) and per-spec model API were reverted (ebd000d). webLlmModel deletes a leftover 9B
download (`RETIRED_MODEL_IDS`) once the 2B has loaded.

## Selection refine, lowercase, one animation (2026-09-23)
- **Why the animation ran twice**: a failed guard (no structure / lost content / echo / invented)
  triggers the second try, which streamed from empty again. The retry is no longer streamed — the
  first answer stays on screen until the better one replaces it.
- **Highlighted text**: a selection refines on its own (`RefineJob.range`), with its own prompt
  ("part of a longer note, do not add headings"), and is written back over that range; Revert puts
  the selection back (a whole-note refine still reverts the whole note). Two guards came from real
  runs: a selection under `REFINE_MIN_SELECTION` (40 chars) is refused — a 24-char fragment made
  Gemma invent a whole meeting agenda — and when both tries invent, the text is left as it was and
  the job errors instead of pasting nonsense. Block markdown inserted mid-line gets its own line.
- **Capitalization**: the prompt asks it to keep the author's casing, and `restoreCasing` puts back
  any word the model capitalized that the author only ever wrote in lowercase (names they did
  capitalize are kept). Notes already written in sentence case are left alone.

## The animation moved into the editor (2026-09-23)
The aurora overlay covered the whole pane even when only a selection was being refined, and it hid
the note behind a streamed preview. Replaced by the skeleton idea from the original mockups, in
place: `shared/notesEngine/src/refineHighlight.ts` is a CodeMirror mark decoration
(`.cm-refining`, skeleton bars in refine.css) over exactly the text being rewritten — the whole
note, or the selection — and it follows edits. Both editors add the extension; both note screens
set/clear the range. The overlay component is now just the status pill (with Cancel), the
"Refined · Revert" bar and the error. The streaming preview, the shimmering copy of the original
and their theme plumbing are gone (refinePreview.ts keeps only `refineSummary`).

### Clean-up pass
- `showRefineRange` no-ops when the range is already lit: the screens call it on every state change,
  and re-setting the decoration restarts the CSS animation (measured: `getAnimations()[0].startTime`
  now stays put across a whole run, downloading → refining → done).
- Nothing displays the streamed text any more, so the manager stops updating state per token
  (`RefineState.refining` carries no output; `refineMarkdown`'s `onOutput` is optional).
- `refineSummary` moved into refine.ts and `refinePreview.ts` is gone; `RefineOverlay` is now
  `RefineStatus` (it is a pill and a bar, not an overlay); the aurora CSS and its comment went with it.

### Short notes (2026-09-23, from local testing)
"Refine kept making things up" fired on real notes. Measured against Gemma: a 13-word note
("idea: a weekly review note that auto links…") became a 180-word essay recommending Notion,
Obsidian and Asana, twice — the guard was right, the model was the problem. Changes:
- Notes under `SHORT_TEXT_CHARS` (400) get one extra prompt line ("keep your answer about as
  short"). The "plays" note went from 87 words (invented) to a stable 38.
- A URL the author never wrote counts as invented (Gemma likes example.com links).
- Empty list items ("- " with nothing after) are dropped in polishMarkdown.
- `RETRY_COVERAGE` is 0.75 again (0.6 let whole opening sentences disappear); the review's warning
  threshold stays at `REFINE_MIN_COVERAGE` 0.6.
- The bail-out message is now "Nothing to organize here — the note is unchanged."
Gotcha: an echo must stay a retry trigger, never a reason to drop an answer — a faithful rewrite
keeps much of the wording, so `best.echo` as a bail-out left 3 of 4 real notes unrefined.
Gotcha for testing: read the note from SQLite with `expect.poll`, not a fixed wait — the editor
saves a beat after the refine lands, and a 500 ms read reports "unchanged" for a note that did change.

### Mixed notes, and a prompt that fits the model (2026-09-23)
From a real note that mixed rough text, already-refined capitalized lines, ids and API keys:
- The casing style is decided once for the whole note, not per chunk — a chunk of previously
  refined text read as sentence case and kept the capitals.
- `restoreCasing` now maps each word to the author's own spelling (their "jev" beats the model's
  "jEv"). In a sentence-case note only odd casing is corrected, since a capital at a sentence
  start is the author's.
- `polishMarkdown` unwraps a `[text](url)` link whose URL is not in the note (Gemma invents them)
  instead of the whole answer being thrown out; only a bare invented link still counts as invented.
- The "too long to be real" rule is 3x (or +60 words), not 2.5x/+40 — structure costs words, and
  the old bound refused notes it should have organized.
- Keys and ids (`vcp_…`, `prj_…`) are protected tokens, so a refine that drops them says so.
- The prompt was getting long. Measured compact vs long on 4 notes × 2 runs: 0.87 vs 0.91 words
  kept, same invention rate — so the rules are now one line and the capitalization clause is gone
  (restoreCasing does it). 537 characters, down from ~1100.

Gotcha (the one that kept the capitals): a note that has been refined before is full of
sentence-initial capitals, and treating those as "how the author writes this word" protected every
one of them. A capital only counts as the author's when it appears mid-sentence (Dana, Slack);
`sourceWordsInContext` tracks that per line, skipping list/heading/quote markers.

### Highlighted text (2026-09-23, second pass)
Refining a selection often did nothing but add a title. Measured three selections, two runs each:
asking the model to "organize this piece" left it as one paragraph (sometimes with a heading on
top, sometimes the paragraph verbatim), while asking it to **break the piece into its separate
points, one bullet each** restructured every time and kept the most detail (0.77–0.95 words kept,
no headings, nothing invented). A "one bullet per point, bold the key terms" variant invented
placeholders ("[group name]", "[date]"), so the plain wording won.
- Selections get that prompt (no Markdown cheat sheet: bullets are all they may use).
- `polishMarkdown(…, selection)` turns any heading the model still writes into bold text, and stops
  promoting bold/"Label:" lines into headings inside a selection.
- The highlight grows to whole lines before it is sent (`doc.lineAt`), so a half-sentence never
  goes on its own — a wrapped line highlighted with Shift+Home used to send "scores. i think we
  can…" and came back as nonsense to-dos.

### Two passes: proofread, then structure (2026-09-23)
Refine bulleted the note but left every typo. Measured on a sprint note with 11 known mistakes
(basicaly, finsh, "than move", "me and jake was", becuase, "right more tests", …): asking for
structure and spelling in one prompt fixed 0/11 twice; a proofread prompt on its own fixed 11/11
twice; proofread-then-structure fixed 11/11 and still bulleted, for ~1.8 s more per chunk
(sprint note end to end: ~10–13 s).
- `proofreadMessages` is pass one ("correct spelling and grammar, change nothing else"), guarded:
  a correction that drops content, loses a protected token or invents is thrown away and the
  author's text goes to pass two unchanged.
- Pass two sees the corrected text, but casing, the report and the invention check still compare
  against what the author wrote — otherwise the proofread's capitals ("Jake", "Friday", "I") count
  as the author's style and survive.
