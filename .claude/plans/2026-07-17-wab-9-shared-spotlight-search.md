# WAB-9 — shared: spotlight search

## Goal
Two searches, on desktop + mobile:
1. **Global (spotlight) search** — find any entity (note/hnote/todo/event/habit) and jump to it.
   - Desktop: Option+Space opens a command-palette overlay.
   - Mobile: a floating global search button opens a modal.
2. **File (in-note) search** — search content *within* the open note. Already implemented via
   CodeMirror `@codemirror/search` (Cmd+F); just needs a simpler, cleaner UI (custom search panel).

## Plan

1. Desktop appState — lift entity selection so spotlight can navigate.
   1. Add `EntityType`→`View` map, `selectedByView` state, `setSelected(view,id)`, `openEntity(type,id)`, and `spotlight` open state to `lib/appState.tsx`.
2. Desktop feature screens — source selection from appState.
   1. Replace local `useState` selection in Note/Hnote/Todo/Event/Habit screens with appState `selectedByView` + `setSelected`.
3. Desktop Spotlight overlay + hotkey.
   1. New `components/Spotlight.tsx` (reuses `useSearchableEntities`, arrow/enter keyboard nav, opens entity via `openEntity`).
   2. Mount in `App.tsx`; add global Alt+Space (and Cmd/Ctrl+K) listener to toggle.
4. Desktop simpler Cmd+F UI.
   1. New `shared/notesEngine/src/simpleSearchPanel.ts` — a minimal custom `createPanel` for `search()` (input, prev/next, match count, close), replacing the default CM panel in `NotesEngine.tsx`.
5. Mobile Spotlight.
   1. New `mobile/src/components/Spotlight.tsx` — floating search button + Modal reusing searchable entities; `router.push` to the entity route.
   2. Mount in root `_layout.tsx`.
6. Verify typecheck/build, log to Linear, commit, push, PR.
