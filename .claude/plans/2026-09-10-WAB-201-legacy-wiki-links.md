---
id: WAB-201
date: 2026-09-10
primitives: [codemirror-decoration-extension, strata-live-mode-reveal]
builds_on: [WAB-200]
gotchas:
  - "Initial local notes may load before the first sync pull. Track processed note IDs, not a single startup flag, so later hydrated notes are backfilled too. The delayed-sync Electron test caught this."
  - "Backfill before mounting editors and only once per note per screen session; otherwise a links query refresh can race the editor's debounced autosave or reinsert a reference the user is editing."
---

# WAB-201 — pr 28 links

Linear: https://linear.app/wabarurse/issue/WAB-201/pr-28-links
Branch: `feature/WAB-201-a`

## Context

PR 28 removed header links in favor of inline wiki links, but existing graph relationships were
never inserted into note content. The new CodeMirror completion menu also retained its light defaults.

## Approach

- `components/legacyWikiLinks.ts` plans missing references from the existing links collection.
  Both note endpoints get their missing references at the top, followed by a blank line and the
  unchanged original body. Duplicate edges and self-links are ignored; existing durable references
  are recognized independently of their aliases. References to missing/deleted notes are skipped.
  Non-note endpoints retain their type/ID with a fallback label. Only content fields are updated.
- `hooks/useLegacyWikiLinks.ts` converts all loaded notes through the existing shared
  `useUpdateNote` hook, preserving SQLite dirty marking and the normal sync scheduler. Notes arriving
  in a later pull are included. The Notes screen holds editors until pending conversion finishes,
  avoiding competing autosaves, and offers Retry on a failed write. Successful writes are
  idempotent across retries/reloads. Each note is processed once per Notes screen session.
- `NoteScreen.tsx` runs that conversion. `NotesList.tsx` and the desktop `NotesEngine.tsx` use the
  body for note labels so a generated link preamble does not replace a note's displayed title.
- `wikiLinkExtension.ts` preserves non-note entity types on clicks and the desktop wrapper routes
  them with the existing global entity navigation. Note links retain their Back stack.
- `styles/global.css` styles completion menus with the app's popover, foreground, border and accent
  tokens, system font, rounded rows, padding, hover/selection states and a shadow.

No schema, dependency, shared-engine, backend, compose, or package-script changes.

## Outcome

- `make link-deps` completed; `npm run typecheck` passed with zero errors.
- `npm test`: 15 files, 141 tests passed, no unhandled errors. New coverage includes bidirectional
  conversion, duplicate/self-link handling, body preservation, idempotence, renamed aliases,
  non-note references, missing notes, and real EditorView click routing.
- `npm run test:e2e`: 15 passed, zero skipped. Two new cases use isolated SQLite and a stub API:
  one starts with local legacy notes, the other delivers them through a deliberately delayed sync
  pull. Both verify saved references on every note, including unselected notes; open Alpha in Notes,
  click Beta, use Back, reload, check no duplicate references, and type `[[` to inspect the menu.
  Neither produced unexpected page/console errors. The original migration assertion failed before
  implementation; the delayed-pull case failed with the initial single-run approach. The menu color
  assertion was inverted, observed failing, and restored to green.
- Inspected the built headless app screenshot: Beta and Gamma appear as inline links above Alpha's
  unchanged body, the notes list still shows Alpha/Beta/Gamma, and the completion menu matches the
  dark UI with a visible selected row.
- `npm run build` passed, producing the local unsigned macOS package.
- `(cd backend && go vet ./... && go test ./...)` passed. Database-gated migration tests remain
  subject to their existing TEST_DATABASE_URL skip; this ticket adds no backend migration.
- Built and ran `backend/docker-compose.local.yml`, `backend/docker-compose.yml` and
  `docker-compose.dev.yml` independently with unique `wab201a-*` project names and `up -d --wait`.
  Both backend `/health` endpoints returned `{"data":{"status":"ok"}}`; API/worker logs were
  inspected. Dev Postgres accepted connections and MinIO reported ready. All containers, networks
  and volumes were removed with `down -v --remove-orphans`.
- `git diff --check` passed; AGENTS.md remains mode 120000; no .env was created.

Conversion runs in desktop Notes against the loaded local collection and fetched relationships.
Already-processed notes are reconsidered on the next Notes screen session, not during typing.
Mobile rendering, cross-device delivery, signed distribution and production secrets/networking were
not verified. File/email references remain visible, but those entity types still have no dedicated
screen in the existing global navigation. Other non-note references use a type/short-ID fallback
label. The original graph rows are preserved.
