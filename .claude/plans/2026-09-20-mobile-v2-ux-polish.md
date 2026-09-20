---
id: mobile-v2-ux-polish
date: 2026-09-20
primitives: [svelte-shared-ui, capacitor-ios, local-first-sync]
builds_on: [WAB-243 (Capacitor rewrite), WAB-45, WAB-233]
gotchas:
  - "A layered screen stack means a pushed screen's `getBoundingClientRect()` is taken MID-TRANSFORM. Anything that measures itself to place something outside the DOM flow breaks: the PencilKit canvas rect (HnoteScreen `rect()` now subtracts the layer's own `translateX`) and `--mobile-file-top` for the attachment overlay (FileScreen re-places after SCREEN_MS)."
  - "Keeping the tab shell mounted under a pushed screen puts a second copy of every list control in the DOM. `inert` + `aria-hidden` on the covered layer takes it out of the accessibility tree, so `getByRole` counts stay 1 and taps cannot leak through mid-animation."
  - "`{#key}` with BOTH `in:` and `out:` transitions keeps two panes mounted for the overlap; `getByRole('button', {name: '+ New'})` then resolves to two elements. The tab cross-fade only fades the arriving pane in."
  - "The e2e harness fakes touches with plain `Event`s and only defines the properties a handler happens to read. Any new touch handler must treat `event.changedTouches` as possibly absent, or it throws into `app.errors` from unrelated specs."
  - "`type=\"search\"` changes the input's ARIA role from textbox to searchbox — it breaks `getByRole('textbox')` in both apps' specs."
  - "Reloading the page on top of the launch sync tears the request down mid-flight and surfaces as an unhandled rejection in `app.errors`. Wait for the footer to stop saying \"Syncing…\" before `app.reload()`."
---

# Mobile v2 — making the phone app feel native

From a second pass over the installed app on an iPhone (2026-09-20). No new features: the app was
already simplified to its core. Everything here is about **feel** — transitions, gestures, feedback
and honesty about what sync is doing — plus the bugs and inconsistencies that pass found.

Branch: `feat/mobile-v2-ux-polish` → main

## Approach

### 1. The screen stack becomes layers (`src/lib/screenTransition.ts`, `App.svelte`, `nav.svelte.ts`)
`App.svelte` rendered one screen at a time, so every navigation was an instant cut — the single
biggest reason the app read as a web page. It now renders the tab shell plus each pushed route as
absolutely positioned **layers**. The arriving screen slides in from the right (300ms,
`cubic-bezier(.32,.72,0,1)` — iOS's own curve, solved in `screenEasing`), the one underneath
parallaxes 30% left in CSS, and back reverses it. Covered layers stay mounted (a back reveals the
list instantly, with its scroll) but are `inert` and `aria-hidden`.

`nav` grew what the animation needs: `direction` (push/pop/none), a per-entry `key` so a
note→note `replace` re-keys its layer, and `drag`/`dragging` for the gesture.

**Swipe back** (`edgeSwipe`) is an action on the app root. A touch starting in the left 20px strip
that goes horizontal claims the gesture, drives `--drag` on the stack (CSS follows the finger, with
the layer underneath un-parallaxing in step) and on release past 35% of the width — or a flick —
pops. A committed swipe hands its progress to the pop transition, so the screen keeps going from
where the finger left it instead of snapping back first. It stands down over the PencilKit canvas,
a sheet or the page manager.

Tabs cross-fade (120ms) with the tab bar fixed.

### 2. Sync says what it is doing (`shared/notesEngine/src/sync/*`, `SyncStatus.svelte`, `FirstRun.svelte`)
The footer only ever read "TwoZero · Synced", which is a lie during a cold start. `statusStore` now
also carries **progress** (`{done, total}`, set by `pull` across the delta and each blob download)
and **`lastSyncedAt`** (set by the scheduler after a clean run). `SyncStatus` reads both:
"Syncing… 24/126" over a thin determinate bar, settling to "Synced · 2m ago". The Handwritten
footer gets the same pill (`HnoteSyncPill`) over its own local-first push state.

A phone with nothing local and no successful sync yet shows `FirstRun` — icon, "Setting up your
notes…", progress — instead of an empty list. **Pull-to-refresh** (`pullToRefresh`) is on both
lists, and rows arriving mid-sync fade in.

### 3. Feedback (`haptics.ts`, `longPress.ts`, `Sheet.svelte`, `mobile.css`)
`@capacitor/haptics` (new dependency; `cap sync` regenerated `CapApp-SPM/Package.swift`) behind
`impact()`/`notify()`, which fall back to the Vibration API off-device so no screen has to guard a
call. Light on tab change, note open, tool change and toggles; medium on a long-press firing;
warning before a destructive confirm; success after a manual sync.

Rows now have a real pressed state, fill in as a long-press builds, and `:hover` is switched off
under `@media (hover: none)` so a dragged finger doesn't leave rows highlighted. A **swipe left**
opens the same row actions — the affordance people try before they guess at long-press.

Sheets fade their backdrop in, slide up, and drag down from the grab handle to dismiss. Lists and
the editor get `overscroll-behavior: contain`. Each list remembers its scroll offset per visit
(`scrollMemory` + `nav.scroll`).

### 4. Bugs
- **Menu tap-through**: `Menu` had no backdrop, so the tap that dismissed it also hit the row
  behind. It now renders one that swallows the tap (shared, so desktop gets it too).
- **First tap after typing swallowed**: the note header's buttons `preventDefault` on
  `pointerdown` and blur in their own handler, so one tap both dismisses the keyboard and acts.
- **Caret dropped mid-title on open**: a note tapped in the list opens in **reading** view. A note
  you just created opens in editing with the caret after the title line (`Route.mode`/`focusBody`,
  `NotesList`'s new `oncreate`).
- **Search field**: padded, `autocorrect/autocapitalize/spellcheck` off, `enterkeyhint="search"`,
  and a clear button.
- **Search snippets**: `noteExcerpt` strips markdown and wiki/link ids, centres the window on the
  match and cuts on a word boundary; the list bolds the matched term.
- **Empty "ATTACHMENTS 0"** in search results is hidden.
- **Notebook canvas went black behind a sheet**: the native view must hide, so the page's saved
  preview is shown in its place.

### 5. Consistency
One sheet for everything (`ActionSheet` now renders through `Sheet`, so the iOS-style action sheet
is gone); one row template (title + date) and one header treatment on both lists; the same sync
pill in both footers; default sort is **Modified (new to old)**; Trash is its own entry instead of
living inside a *sort* menu; the notebook toolbar is one row (tools, colours, a labelled stroke
stepper, undo/redo, a tappable "2/11" page indicator, "⋯"); clearer swatch selection; empty states
in one voice.

## Not done
- **Italic markers in reading mode (#10).** Not reproducible from the code: strata-editor hides
  emphasis markers in `read` mode (`cursorLine = -1`, so no line is "active"). The reported
  `*based on v0.3*` was most likely not parsed as `Emphasis` at that spot. Needs the actual note to
  chase; changing shared rendering on a guess would be worse.
- **Naming a new note from its first line (#4).** The brief said "consider"; left as
  `new note (n)`, which the engine's `nextTitleSql` owns.
- **Swipe-left as a direct Delete/Bookmark (#5).** It opens the row's actions instead — the same
  destination as long-press, without wiring destructive actions through DOM clicks on a shared
  component.

## Verification
`npm run typecheck` · `npm test` (426) · `npm run test:e2e` (41) · `check:v2` · desktop/v2 e2e (48)
· `test:rust` (22) · mobile `typecheck`/`test` (13)/`test:e2e` (17, incl. the new `feel.spec.ts`)
· `go vet ./... && go test ./...`.
