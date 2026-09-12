---
id: obsidian-core-notes-parity
date: 2026-09-12
status: implemented-device-acceptance-pending
scope: notes-formatting-links-graph-everyday-ux
reference_desktop: Obsidian 1.13.7 on macOS
reference_mobile: Obsidian 1.13.7 (365) through iPhone Mirroring
baseline_commit: 06bbf46f6cda8161f38917c58ea6c61a80c7325e
primitives: [notes-editor, markdown-compatibility, reference-index, notes-graph, notes-navigation]
builds_on: [WAB-9, WAB-15, WAB-120, WAB-122, WAB-176, WAB-180, WAB-192, WAB-193, WAB-194, WAB-200, WAB-201, WAB-215, WAB-216]
gotchas:
  - "The installed TwoZero builds are not attested to this commit. Separate device observations from source findings."
  - "The source graph bundle had unbound React calls from classic JSX. Fixed and exercised in a browser; installed phone provenance remains unverified."
  - "Mobile now hosts the same CodeMirror surface as desktop in a bundled WebView; physical keyboard/touch/accessibility acceptance is pending."
  - "Textual references and explicitly authored entity relationships need different semantics."
  - "Mirroring input timing altered some test text. Those artifacts are not product defects."
---

# TwoZero core notes parity — desktop and iPhone

TwoZero's notes section should match Obsidian's core writing and navigation experience: formatting, connected notes, graph exploration, and comfortable everyday use. This plan combines the desktop comparison with hands-on testing of both installed iPhone apps through iPhone Mirroring.

The audit found a split source/preview mobile editor, unsupported Obsidian formatting and wiki links, and a graph that did not display nodes in the installed build. Desktop had a richer editor but lacked complete mode controls, formatting commands, contextual links, content search, and graph navigation. The implementation record below describes the changes now made to source.

This document replaces the earlier broad desktop inventory. **Canvas, Bases, community plugins, plugin APIs, Publish, Obsidian Sync interoperability, CLI, audio recording, and service/ecosystem replication are outside this plan.** Core does not mean every item Obsidian calls a “core plugin.” Preserve TwoZero's all-in-one navigation and local-first SQLite architecture; replicating Obsidian's filesystem/vault architecture is not a prerequisite for this scope.

## Visual follow-up

The user rejected the first implementation’s appearance. The [visual refinement record](2026-09-12-obsidian-visual-refinement.md) documents the second Computer Use comparison and changes to the actual app shell, editor styling, file explorer, quick switcher, graph controls and mobile navigation. Its verification supersedes the earlier appearance check below.

## Implementation record — 2026-09-12

The core upgrade is implemented in the checkout. This does **not** attest the older installed iPhone binary or establish pixel-for-pixel Obsidian equivalence. The original comparison below remains a record of the starting point.

| Area | Implemented behavior | Acceptance coverage |
| --- | --- | --- |
| Continuous editor / F01–F05, F08, U01 | Desktop and mobile use `EditorSurface`: Live Preview, Source and Reading, selection-aware formatting toolbar, scoped shortcuts, undo/redo, tasks/list nesting, folding, code-fence completion and in-note search. Reading suppresses keyboard editing. | Real CodeMirror command tests and built Electron interactions; the generated mobile editor is exercised at phone width through its message bridge. |
| Rich syntax / F03, F06–F10 | Highlight, callout, math, footnote and comment semantics; editable table cells, Tab navigation, row/column operations, sorting/alignment; preserved image/PDF preview/size syntax. Math uses native MathML from Strata's KaTeX output, avoiding duplicate unstyled HTML and remote fonts. PDF export includes richer constructs and note embeds. | Syntax/export unit tests; rendered fixture, table edits and offline cached image in the mobile bundle; desktop attachment resize/reopen/preview/copy tests. |
| References / L01–L06 | Shared local index for readable and typed-ID links, aliases, headings/blocks, tags, source offsets, backlinks/outgoing excerpts and unlinked mentions. Missing-note creation, heading/block navigation, whole-line note/section/block transclusion with cycle protection. Renaming rewrites resolved readable references in a SQLite batch while preserving authored aliases. | Parser/resolver/rename tests and built UI tests covering creation, navigation, persisted rename, backlinks and embeds. Legacy typed aliases are preserved as authored text. |
| Text versus relationships / L05 | Textual graph edges derive from note content and disappear when the reference is removed. Picker selections no longer create redundant API edges. Automatic legacy backfill is removed from the active screen; explicit existing relationships remain in Related items and the wider graph. | Existing local and delayed-sync relationship fixtures retain their original bodies; graph removal test edits actual Markdown and verifies the underlying notes remain. |
| Graph / G01–G06 | Both apps use the shared graph/model. Automatic JSX fixes the source bundle's free `React` calls. Native wrapper has measured size, startup timeout, error/process-recovery and Retry. Notes/all-items/local views, depth/direction/neighbor controls, orphans, tags, attachments, search, groups, labels/arrows/sizes/repulsion, recenter and configured saved views. Camera fit waits for simulation coordinates. | Pure graph model tests; actual offline generated bundle boot, visible-node hit testing and bridge click event; desktop graph navigation/settings tests. Physical gestures and the installed phone build remain unverified. |
| Finding / U02–U06 | Local body search with snippets and offsets, tag/path/task filters, fuzzy notes switcher with aliases/create, title-path folder grouping, sort/pin/trash recovery. Desktop tabs/history/split/inspector; mobile open-note switcher, Back/Forward, outline and compact actions. Per-note mode and position persist. | Combined built desktop workflow, reload and offline reopen; mobile typecheck, bridge tests and iOS production export. |
| Reliability / U09 | Serialized local autosave queues, navigation/background flushing, stale bridge-message protection, cached media resolution, recoverable WebView errors. Online relationship/other-entity query failures no longer replace local notes or note graphs with an error screen. | Local persistence/reopen tests, offline API failure fixture and stale-version mobile bridge test. Force-quit durability, simultaneous-device conflicts and physical interruptions remain acceptance work. |

Build the committed self-contained assets with `npm run build:mobile-web`. Mobile start/iOS/Android/web npm scripts and root E2E preparation rebuild them. The mobile note actions show the native version/build and generated editor hash, so future phone comparisons can identify the tested build. No new dependency installation, migration, backend API change or `.env` is required.

### Final implementation verification

- `make link-deps` completed; no dependency installation.
- `npm run typecheck`: passed with zero errors.
- `npm test`: **25 files / 191 tests passed**, no unhandled errors reported.
- `npm run test:e2e`: **23 passed, zero skipped** against a fresh built, headless Electron app and isolated temporary profiles. Build-time `VITE_API_URL` explicitly targeted the task-owned stub at `127.0.0.1:18463`. Existing image/PDF/copy, select-all, task/list, title, Google-connection and graph-name regressions remain green. New cases exercise the core fixture, rename/backlinks/embeds, offline reopen, source/reading transitions, shortcuts/code fences, desktop graph node navigation, and generated mobile graph/editor bridges. An intentionally inverted graph-width assertion was run and failed, then restored.
- Backend `go vet ./... && go test ./...`: passed. Go results were cached; database-gated cases and containers were not newly validated.
- `npm --prefix mobile run typecheck`: passed. Clean iOS production export completed to `/tmp/twozero-notes-ios-final`; Hermes bundle **8.9 MB**, generated editor **5414530247a5**. Expo emitted Tamagui configuration warnings but completed the export. This export is not an installed/signed phone build.
- Reviewed screenshots of the desktop reading/local graph screens and the bundled editor at 390 × 844. This caught and fixed duplicate math rendering, graph initial camera placement and narrow-screen horizontal clipping.
- `git diff --check`: clean. AGENTS.md remains symlink mode `120000`. No `.env` was created or modified; ignored app `.env` files predate this task. Unrelated `.DS_Store` and `.worktrees/` changes were preserved, and generated TypeScript build-info noise was removed. The owned API stub was stopped after verification.

### Remaining acceptance and intentional limits

- Install/run the new mobile build and exercise the software keyboard, IME, selection handles, accessibility/large text, photo/PDF pickers, graph pinch/pan/tap, offline cold launch and background/process interruption on the physical iPhone. The installed apps inspected during the audit have not been updated by this implementation task.
- Compare fresh desktop/phone screenshots with the chosen Obsidian theme before claiming visual identity. A browser at phone width proves the bundled renderer, not native layout or touch ergonomics.
- Folder grouping uses existing title paths; it is not a filesystem vault. Metadata supports the lightweight tags/aliases subset. Search supports practical text/tag/path/task queries, not Obsidian's entire query language.
- Transclusions currently render as blocks when an embed occupies its own line. Mixed prose with an inline embed retains editable source. Saved graph configurations include filters/focus/display/forces, not a persistent physical simulation or exact pan/zoom pose.
- Rename writes guard against overwriting source content changed concurrently during the operation. Concurrent multi-device rename/edit merging and exceptionally large notes/graphs need dedicated acceptance; no performance or conflict-resolution equivalence is claimed.

## Evidence and coverage

| Evidence | Meaning |
| --- | --- |
| Observed | An action and its visible result were inspected in the installed app. |
| Menu | A control or command was visible; its complete behavior was not exercised. |
| Source | Current checkout or installed dependency implementation was inspected. This does not attest to the installed phone binary. |
| Tested | Relevant existing automated tests passed. This establishes their covered scenarios only. |
| Unverified | Insufficient evidence; must not be counted as a match or a confirmed defect. |

- **Desktop reference:** Obsidian 1.13.7. Experiments used a separate vault at `/private/tmp/TwoZero Desktop Audit 2026-09-12`; the original vault was reopened afterward.
- **iPhone reference:** Obsidian **1.13.7 (365)**, verified in its General screen. Used the existing vault and synthetic audit notes.
- **TwoZero:** installed desktop and iPhone apps inspected, supplemented by current source at the commit above and fresh desktop test builds. Exact installed TwoZero build identifiers were not established. The desktop installation's older Spotlight labels differed from current source.
- **Phone coverage:** portrait iPhone Mirroring with a hardware-keyboard-style input path. No claim about on-screen keyboard ergonomics, pinch gestures, dictation, IME, VoiceOver, iPad, or measured performance.
- **Input caveat:** fast remote typing, paired Markdown characters, selection timing, and smart punctuation altered some synthetic input. Corrected critical names with paced entry. A malformed table separator does not establish a table-rendering bug.
- **The tables below describe the pre-implementation audit.** See the implementation record for current source behavior and verification.

## What was tried on iPhone

| ID | Workflow | Observed result |
| --- | --- | --- |
| M01 | Inspect Obsidian navigation and version | Version 1.13.7 (365); file sidebar; note title; view/more controls; back/forward, quick switcher, new note, tab counter and action menu. |
| M02 | Create an Obsidian audit note; type a heading; select text and use Cmd+B | Heading rendered when the caret left it. Cmd+B produced bold Markdown. Switching away from editing hid syntax and rendered bold text. |
| M03 | Inspect editing controls and task command | Accessory row exposed undo/redo, task/link/tag/attachment/heading/bold controls. Cmd+L produced a task; Return produced another empty task. Full list/selection equivalence remains unverified. |
| M04 | Open Obsidian quick switcher and command palette | Both opened with Cmd+O / Cmd+P and showed searchable results. The palette exposed global graph, local graph, internal-link and backlink commands. |
| M05 | Enter a wiki-link opener, follow a missing target, rename it | Suggestions appeared; following the unresolved link created a note. Renaming the synthetic target to `TZ Mobile Target` offered Do not update / Just once / Always update. Just once reported **1 link updated in 1 file**. |
| M06 | Open global graph and inspect settings | Nodes rendered, including isolated notes. Filters exposed search, tags, attachments, existing files only, and orphans. Groups, Display and Forces sections were present. Tapping a node opened its note. |
| M07 | Open local graph around synthetic target | Two connected nodes and an edge rendered. Filters exposed depth, incoming/outgoing/neighbor links, tags, attachments and existing files only. The tab counter became 2. |
| M08 | Create and rename two TwoZero notes | Notes were created from + New. Separate titles persisted and appeared in the flat list. The editor showed source above a separate Live Preview, with Checklist / Photo / File controls. |
| M09 | Enter formatting fixture into TwoZero | Preview rendered heading, bold, italic, strikethrough and task checkboxes. Highlight markers, callout type marker, wiki link and inline math remained literal syntax. |
| M10 | Tap a preview task, leave, switch apps, and reopen | The task became checked. Reopened note retained content, title and both checked task states. This is a warm-session persistence check, not a force-quit/offline test. |
| M11 | Link the two synthetic notes through TwoZero's Link dialog | Chosen note moved into Linked. The target's body stayed empty: creating an entity relationship did not insert a textual note link. |
| M12 | Open TwoZero Graph; search; revisit; background/foreground | Header reported **17 items · 13 links**, while the canvas stayed blank. Search, clearing search, revisiting the tab and later foregrounding did not show nodes. Node tapping and graph touch behavior could not be verified. |
| M13 | Inspect TwoZero navigation and search affordance | Six app feature tabs, note Back control, flat note list, small pin/delete actions, and floating all-app search. Source confirms the floating control is TwoZero Spotlight. |
| M14 | Run mobile static verification | `npm --prefix mobile run typecheck` passed with exit code 0. This does not validate WebView rendering on the installed device. |

Desktop observations retained from the first pass: Source/Live Preview/Reading; standard and advanced Markdown rendering; tasks and indentation; alias quick switcher; tag/property search; backlinks with excerpts; a target rename updating three references while preserving an explicit alias; folders/sort controls; graph settings; and the installed TwoZero notes/search shell. Specific desktop feature confidence appears below.

Synthetic notes left for reproduction in **each phone app**: `TZ Mobile Audit 2026-09-12` and `TZ Mobile Target`. TwoZero has an explicitly created relationship between them. Obsidian has a textual reference and the renamed target. Only synthetic notes were deliberately edited; experiments do not form a pristine identical fixture, so use the acceptance fixture below for implementation testing.

## Formatting and editor differences

| ID | Obsidian baseline | TwoZero desktop | TwoZero iPhone | Required result |
| --- | --- | --- | --- | --- |
| F01 | Source, Live Preview and Reading on desktop; mobile rendered/editing transitions observed | Live mode wired; dependency exposes more modes, but app does not surface them (Source) | Plain multiline TextInput above separate preview; both occupy the phone screen (Observed/Source) | Single continuous writing surface with source/live/reading controls, preserved caret and scroll, and matching document semantics on both platforms. |
| F02 | Headings, bold, italic, strike, code, quotes, lists and rules; desktop fixture rendered; mobile heading/bold observed | Broad basic rendering present (Source) | Heading/bold/italic/strike observed; code/quote/list styles present (Source) | Verify common syntax, escaping, nesting, wrapping and blank lines using one fixture. Existing rendering should be retained. |
| F03 | Highlights, callouts, math, footnotes and hidden comments rendered in desktop fixture | Strata extensions provide these constructs (Source); exact interaction parity unverified | `==highlight==`, `[!info]` and `$E=mc^2$` stayed literal (Observed). No corresponding custom extensions in active renderer (Source); footnotes/comments not independently exercised | Use the same supported Markdown dialect on both devices. Callout titles/folding, math and footnote navigation need explicit acceptance checks. |
| F04 | Formatting commands, selection transforms and shortcuts; mobile Cmd+B worked | No complete formatting command layer; Cmd+B is also app sidebar toggle and Cmd+K opens Spotlight (Source) | Toolbar offers Checklist/Photo/File; no broad formatting toolbar in active editor (Observed/Source) | Add bold, italic, strike, highlight, heading, quote, code, link and list actions. Preserve selection and undo; scope editor shortcuts ahead of app navigation. |
| F05 | Task widgets, Cmd+L, list continuation and indentation | Click tasks, Cmd+L, Tab/Shift+Tab implemented and tested | Preview task click persisted (Observed); Checklist source transform exists, but no smart Enter/indent layer found (Source) | Match task/list creation, continuation, empty-item exit, nesting, multi-line changes and undo on touch and keyboard. |
| F06 | Desktop tables render; official docs describe cell and row/column editing | Rendered table widget, no complete direct cell-edit/menu workflow found (Source) | Table styles/parser support exist (Source). Live table test was invalidated by remotely altered separator characters | Editable tables with cell navigation, row/column insertion/deletion and alignment. **Mobile table fidelity is unverified, not confirmed missing.** |
| F07 | Fold headings/lists; outline and navigation commands visible on desktop | No exposed heading/list folding or outline in active notes UI (Source) | No folding or outline in active note screen (Observed/Source) | Collapse sections and navigate headings without losing editing position. |
| F08 | Normal undo/redo and selection; mobile accessory controls visible | CodeMirror history; note-scoped select-all tested | Native text selection; no comparable editor undo/redo controls in observed toolbar | Verify predictable undo grouping, caret placement and long-note editing, including touch selection and keyboard avoidance on a physical phone. |
| F09 | Images and file embeds are part of core notes; full reference media workflow not exercised | Image/PDF widgets, local cache, sizing, lightbox and copy behavior have implementation/tests | Photo/File controls and custom image/PDF rules exist; picker and rendering workflows not exercised | Test image/PDF insertion, display, source representation and reopen on both platforms. Avoid expanding this into full media-management parity. |
| F10 | Consistent meaning across editing and reading | Separate PDF renderer omits some richer editor constructs (Source) | A different renderer already produces different semantics for the same syntax | Establish one syntax/rendering contract; include export if offered. No silently literal callouts/math or omitted content in a supported view. |

Core-formatting references for cases not fully exercised: [Basic formatting](https://help.obsidian.md/Editing+and+formatting/Basic+formatting+syntax), [Advanced formatting](https://help.obsidian.md/Editing+and+formatting/Advanced+formatting+syntax). These document the reference; they do not prove TwoZero support.

## Note connections and graph differences

| ID | Obsidian baseline | TwoZero desktop | TwoZero iPhone | Required result |
| --- | --- | --- | --- | --- |
| L01 | Human-readable wiki links, suggestions and missing-note creation; creation observed on phone | Picker creates typed references such as `[[note:UUID\|Label]]`; typed-ID navigation tested | Typed `[[TZ Mobile Target]]` stayed plain text (Observed); no wiki resolver in active preview (Source) | Resolve existing typed IDs and readable note links consistently; suggestions, create/follow and missing-target states on mobile and desktop. |
| L02 | Heading/block/same-note links; embedded heading observed on desktop | Note-title picker excludes current note; callback opens note without a heading/block destination (Source) | No internal-note link integration in renderer (Source) | Complete targets by note/heading/block and navigate to the exact source location. |
| L03 | Rename updates source references; explicit aliases retained on desktop; one-link rename update observed on phone | Stable UUID survives rename, but inserted display label is a snapshot; no inbound-label rewrite found (Source) | Independent relationship label uses note title; raw wiki text is not resolved (Source/Observed) | Preserve authored aliases, refresh generated labels, and keep links readable and correct after rename. |
| L04 | Backlinks/outgoing links with source excerpts; desktop backlinks observed, mobile commands visible | Unused NoteLinksHeader is not mounted; generic edges do not supply contextual source references (Source) | Link modal lists entity relations without source excerpts or tap-to-open linked labels (Source) | Directed backlinks/outgoing links with source snippets and navigation; useful unlinked mentions after the reference index exists. |
| L05 | Textual links define the note graph | Picker also creates separate API edges; deleting Markdown does not remove the corresponding edge; legacy backfill can add references on remount (Source) | Link modal creates an entity edge without changing note text (Observed) | Derive textual references locally from content. Keep deliberately authored cross-entity relationships distinguishable; avoid stale/duplicate edges or resurrected links. |
| L06 | Whole-note/heading/block embeds remain connected to source | No note-transclusion resolver in active app (Source) | No note-transclusion resolver in active app (Source) | Render linked note content, track backlinks, navigate to source, and handle missing/cyclic embeds. |
| G01 | Global graph rendered and node tap opened a note on iPhone | Active desktop graph has no node-open handler (Source) | **Canvas blank with 17 items/13 links (Observed)**. Current source has WebView rendering and node-route bridge, but runtime navigation is unverified | First make the installed graph render reliably, with visible loading/error/retry states. Then verify tap/click-to-open and return-to-graph context on both devices. |
| G02 | Global notes graph and local graph; phone local graph showed connected pair | One global graph mixing notes, handwriting, tasks, events and habits (Source) | Same cross-entity dataset; no local-note graph controls (Source) | Add a notes graph and current-note local graph; retain the useful wider TwoZero graph. |
| G03 | Filters for search, tags, attachments, unresolved/existing targets and orphans; phone local depth/direction controls observed | Connected nodes only by deliberate WAB-180 behavior; no equivalent filter panel | Connected nodes only; search field exists (Observed/Source); shared renderer would dim unmatched labels, not filter dataset (Source) | Add notes/type filters, orphan control and local depth/incoming/outgoing/neighbor options. Respect existing connected-entity default when introducing notes views. |
| G04 | Groups, display and forces panels on both platforms; desktop display controls inspected | Fixed entity styling and graph behavior (Source) | Shared graph uses fixed entity styling/physics (Source); canvas interactions blocked in installed build | Add configurable groups/colors, label density, arrows, node/link sizes and forces; verify defaults visually before claiming equivalent behavior. |
| G05 | Graph exploration must remain usable on a small screen | Mouse graph interactions need reference comparison | Pinch, pan, recenter, hit areas, labels and dense graphs could not be tested | Physical-device acceptance for pan/zoom/tap conflicts, readable labels, local focus and returning from a node. |
| G06 | A saved graph/view should restore meaningful state | “New graph” records only id/name, no distinct configured view (Source) | Same name-only saved records (Source); creation not exercised | If this control remains, save actual filters/focus/view state and restore it. A name alone must not imply a separate graph. |

**Graph blocker reproduction:** in the installed TwoZero iPhone app, link the two audit notes via Link, open Graph, and observe the nonzero item/link counts with a blank canvas. Revisit the tab, search/clear search, and foreground the app again. Obsidian rendered global and local nodes in the same mirroring session, so this is not a universal inability to view graph pixels through Mirroring. Root cause remains unverified: inspect the installed build, WebView startup/ready messaging, bundled graph asset and container sizing before assigning a code fix.

The graph edge-removal/backfill risk is source-derived, not a separately reproduced destructive experiment. Do not remove existing user relationships to test it.

Reference details: [Internal links](https://help.obsidian.md/Linking+notes+and+files/Internal+links), [Embedding files and notes](https://help.obsidian.md/embeds), [Graph view](https://help.obsidian.md/Plugins/Graph+view).

## Everyday notes UX differences

| ID | Obsidian baseline | TwoZero desktop | TwoZero iPhone | Required result |
| --- | --- | --- | --- | --- |
| U01 | Note-focused surface, file sidebar and compact navigation; mobile editor gets most of the screen | Notes inside all-app feature shell; one selected note | Header, separate Link/Delete row, title, insertion row, source pane and preview compete vertically | Keep TwoZero navigation, but prioritize writing space. Put secondary/destructive actions in a menu and provide a compact formatting accessory. |
| U02 | Folder tree, sorts and reveal controls on desktop; file sidebar on phone | Flat list, fixed pinned/creation ordering (Source) | Flat list with + New and small pin/delete controls (Observed) | Basic organization, sorting, pin/favorite and clear current-note location; folder-like organization can use existing storage. No external-vault rearchitecture required. |
| U03 | Multiple tabs, history; desktop splits; phone tab counter/local-graph tab observed | No note tabs/splits; wiki-only back stack, no forward (Source) | Navigation stack and feature tabs; no note tab/history workspace (Source) | Desktop note tabs/splits; mobile compact open-note switcher with dependable back/forward and per-note scroll/caret restoration. |
| U04 | Quick switcher searches notes; desktop alias lookup observed | All-app Spotlight title substring, first 50 results | Floating all-app Spotlight; source uses title substring, first 50 results | Fast notes-focused fuzzy switcher, recent notes, aliases and create action. Preserve global all-app search as a separate useful tool. |
| U05 | Note-body search with contextual results; desktop tag/property search observed | Spotlight searches labels only; separate minimal in-note find | Spotlight searches labels only; no dedicated content/in-note search exposed in active notes UI (Source) | Local full-text search with snippets and jump-to-match, then practical tag/task filters. Add in-note find on mobile. |
| U06 | Properties/tags, outline and links help orient within notes | Some syntax rendering, no complete active metadata/outline inspector | No properties/tags/outline UI in active note screen (Source) | Lightweight tags/aliases and heading outline connected to search and links. Broad database/property-formula features remain outside scope. |
| U07 | Appearance/editor controls inspected; phone settings lists Appearance/Interface/Editor | Dark-only notes styles; limited relevant preferences | Hard-coded dark note styling and compact/low-contrast controls in observed screen | Match the chosen Obsidian reference spacing/typography, theme behavior, readable line length and touch targets. Measure screenshots before claiming pixel-level identity. |
| U08 | Clear view/menu actions and recoverability expected for routine editing | Desktop trash/restore path exists (Source) | Tiny row delete and prominent detail Delete; no recovery UI in inspected notes screens (Source) | Safer discoverable note actions, explicit recovery/undo path, readable labels and accessible hit areas. No actual deletion tested here. |
| U09 | Notes should remain dependable across navigation and app lifecycle | Local-first hooks present; startup notes UI also depends on link migration (Source) | Warm-session title/content/task persistence observed; local-first hooks/autosave present (Source) | Verify save while navigating, rapid note switch, background/foreground, force quit and offline reopen. Do not confuse current typecheck with lifecycle proof. |

Reference for content-search behavior: [Obsidian Search](https://help.obsidian.md/Plugins/Search). Full query-language compatibility is subsequent refinement; basic body search and useful results come first.

## Implementation sequence and acceptance criteria

Priorities are within the narrowed core scope. Graph is a first-stage concern.

### 1. Restore the mobile graph and establish build provenance — P0

- Identify installed TwoZero version/build and reproduce against current checkout.
- Diagnose the blank canvas without assuming a WebView cause. Add useful error/loading/retry feedback where a failure would otherwise leave an empty pane.
- Accept when two linked synthetic notes render as nodes/edge on a physical iPhone, tapping each opens it, Back restores graph context, and behavior survives background/foreground. Verify desktop node opening too.

Covers G01 and prerequisite for G05. A static typecheck is not sufficient acceptance.

### 2. Bring mobile writing to the desktop editor contract — P0

- Prototype an Obsidian-style continuous mobile editor using the existing desktop syntax contract. Evaluate a WebView-hosted editor versus a native implementation with the same semantics; choose based on selection, keyboard, performance and accessibility results.
- Support source/live/reading presentation, common formatting actions and usable writing space.
- Accept when identical Markdown renders equivalently on desktop/phone for headings, emphasis, highlights, callouts, tasks, tables, math, footnotes and comments. Verify caret stability, selection, undo and keyboard visibility during edits.

Covers F01–F06, F08/F10 and U01. Do not label the current separate preview as live editing parity.

### 3. Make internal links consistent and locally indexed — P0

- Index note references, headings, block IDs, tags/aliases and source ranges locally. Recompute after local edits and sync changes.
- Resolve both existing typed-ID links and readable note references. Derive textual graph edges from content while preserving explicitly authored cross-entity relationships.
- Accept when creating/following a link, renaming a target, changing an alias, deleting the reference, undoing, and reopening all produce correct text, backlinks and graph edges on both devices.

Covers L01–L05. Existing notes remain local-first through shared hooks; do not introduce UI calls to the notes HTTP API.

### 4. Complete graph exploration — P1

- Notes-only and wider entity views; local graph; orphan visibility; search/filtering; local depth/direction; groups and display controls.
- Persist actual configurations for saved graphs if retained. Preserve existing connected-only entity behavior as an explicit default.
- Accept with a fixture containing connected notes, one isolated note, a missing target and a tagged note. Compare filter results, node destinations, local depth and state restoration. Verify touch pan/zoom independently on device.

Covers G02–G06. Visual and physics tuning should be compared with Obsidian after functional checks pass.

### 5. Complete core editing and link navigation — P1

- Scope desktop shortcuts; add mobile formatting accessory and note action menu.
- Table cell editing, list/task behavior, folding/outline, heading/block destinations and note embeds.
- Accept with selection-aware commands, one-step undo, list nesting/continuation, table operations and exact destination navigation. Test link/embed cycles and missing targets using synthetic notes.

Covers F04–F09 and L02/L06. Reuse tested task, indentation, selection and media behavior rather than replacing it unnecessarily.

### 6. Improve finding and moving between notes — P1

- Full-text search with snippets, notes quick switcher, basic organization/sorts, tabs/history and per-note position restoration.
- Add lightweight metadata/outline/backlink panels; keep phone controls compact.
- Accept when a body-only phrase is searchable, selecting its result reveals the match, and navigating via search/link/graph has consistent Back behavior. Verify recent/open note restoration.

Covers U02–U06 and L04.

### 7. Match visual and lifecycle behavior — P1

- Compare reference screenshots for the notes list, editing, reading, search, link suggestions, backlink view, global graph and local graph.
- Tune typography, spacing, contrast, line length, theme and touch targets. Add recoverable deletion UX.
- Accept after physical-phone keyboard, touch selection, VoiceOver, large-text, offline reopen and interruption checks. Measure long-note/dense-graph behavior before setting performance claims.

Covers U07–U09. These checks are still outstanding; iPhone Mirroring did not validate them.

## Shared acceptance fixture

Use clean synthetic notes in isolated test storage. Do not treat the manually entered audit notes as a golden fixture because remote typing altered a few characters.

`TZ Reference`:

````markdown
# Formatting

**Bold**, *italic*, ~~strike~~, ==highlight== and `inline code`.

- [ ] First task
  - [x] Nested task

> [!info] Callout
> Helpful text.

| Feature | Value |
| --- | --- |
| Mobile | Test |

[[TZ Target]]
[[TZ Target#Destination|Heading alias]]
![[TZ Target#Destination]]

Inline math $E=mc^2$.

A footnote[^1].
[^1]: Footnote detail.

%%Hidden comment%%

#core-audit
````

`TZ Target`:

```markdown
# Destination

Target content.

Referenceable paragraph. ^target-block
```

Also create `TZ Isolated` with no links. Exercise rename, remove/undo reference, missing target, source/read transitions, task toggle, table edits, body search and graph navigation. Keep explicit expected results for each case; do not infer interaction parity from a screenshot alone.

## Audit baseline verification (before implementation)

The earlier desktop pass ran the required repository sequence:

1. `make link-deps` — completed without installing dependencies.
2. `npm run typecheck` — passed, zero errors.
3. `npm test` — **20 files, 164 tests passed**, no unhandled errors reported.
4. `npm run test:e2e` — fresh built Electron app, **19 passed, zero skipped**. Used isolated temporary user data, an audit-owned API stub on 127.0.0.1:8080, renderer build URL set to that stub, and headless mode.
5. `(cd backend && go vet ./... && go test ./...)` — passed; DB-gated integration cases were not enabled. Cached results are not new container/database validation.

This mobile pass additionally ran `npm --prefix mobile run typecheck` successfully. Existing automated checks establish a baseline, not Obsidian equivalence and not the installed phone graph's correctness.

During the audit, no code/dependency/configuration changes, deployments, plugin installs or container validation were performed. No .env was created. Unrelated checkout changes were preserved. Actual software-keyboard layout, IME, accessibility, force-quit/offline behavior, sync conflicts, detailed mobile tables/media, graph gestures and large datasets remain unverified. Installed TwoZero build identification is a prerequisite for attributing observed defects to current source.

## Source map

References are relative to this plan for portability. Dead components and dependency capabilities are explicitly distinguished from active UI.

| Area | Inspected sources |
| --- | --- |
| Desktop note workspace | [NoteScreen](../../desktop/src/renderer/src/features/notes/NoteScreen.tsx), [NotesList](../../desktop/src/renderer/src/features/notes/NotesList.tsx), [FeatureShell](../../desktop/src/renderer/src/components/FeatureShell.tsx) |
| Desktop editor and commands | [Shared NotesEngine](../../shared/notesEngine/src/NotesEngine.tsx), [task shortcut](../../shared/notesEngine/src/taskListShortcut.ts), [list indentation](../../shared/notesEngine/src/listIndentExtension.ts), [find panel](../../shared/notesEngine/src/simpleSearchPanel.ts); installed Strata distribution inspected for renderer/mode support |
| Desktop links | [Desktop NotesEngine](../../desktop/src/renderer/src/components/NotesEngine.tsx), [wiki extension](../../desktop/src/renderer/src/components/wikiLinkExtension.ts), [legacy link hook](../../desktop/src/renderer/src/hooks/useLegacyWikiLinks.ts), [unused NoteLinksHeader](../../desktop/src/renderer/src/features/notes/NoteLinksHeader.tsx) |
| Desktop search/style/export | [Spotlight](../../desktop/src/renderer/src/components/Spotlight.tsx), [search entities](../../desktop/src/renderer/src/hooks/useSearchableEntities.ts), [sidebar shortcuts](../../desktop/src/renderer/src/components/ui/sidebar.tsx), [App shortcuts](../../desktop/src/renderer/src/App.tsx), [PDF export](../../desktop/src/renderer/src/lib/exportNotePdf.ts) |
| Desktop graph | [Active GraphScreen](../../desktop/src/renderer/src/features/graph/GraphScreen.tsx) |
| Mobile editor | [NotesEngine](../../mobile/src/components/NotesEngine.tsx), [task/source helpers](../../mobile/src/components/notesEngineUtils.ts), [note detail](../../mobile/src/app/notes/[id].tsx) |
| Mobile notes/navigation/search | [Notes list](../../mobile/src/app/(tabs)/notes/index.tsx), [feature tabs](../../mobile/src/app/(tabs)/_layout.tsx), [root lifecycle](../../mobile/src/app/_layout.tsx), [Spotlight](../../mobile/src/components/Spotlight.tsx), [LinkPicker](../../mobile/src/components/LinkPicker.tsx) |
| Mobile graph | [Graph screen](../../mobile/src/app/(tabs)/graph/index.tsx), [dataset/routes](../../mobile/src/features/graph/data.ts), [native WebView wrapper](../../shared/graph/src/Graph.native.tsx), [shared canvas renderer](../../shared/graph/src/core/ForceGraph.tsx) |
| Local notes storage | [Schema](../../shared/notesEngine/src/local/schema.ts), [repository](../../shared/notesEngine/src/local/repo.ts), [sync pull](../../shared/notesEngine/src/sync/pull.ts), [sync push](../../shared/notesEngine/src/sync/push.ts) |
| Existing desktop runtime checks | [Electron specs](../../desktop/e2e), [test API stub](../../desktop/e2e/stubApi.ts) |
