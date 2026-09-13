---
id: note-titles-from-content
date: 2026-09-13
primitives: [stored-entity-titles, local-first-sync, data-repair-migration]
builds_on: [WAB-216]
gotchas:
  - "A PL/pgSQL integer FOR loop declares its own counter; the outer variable of the same name stays NULL after the loop. Copy the index out before EXIT."
  - "Real bodies rarely start with a heading: leading lines are often [[note:…|label]] references or ![embeds]. Derive from the first text line, as the pre-0013 list label did."
  - "The 0013 migration test must stop at 14: a full Up() now includes 0015, which lifts its '# Keep body' fixture."
---

# Lift the first line of every note into its stored title

## Context

Migration 0013 gave every note a numbered `new note (x)` default and deliberately never derived a
title from Markdown. Before that, the desktop/mobile lists labelled a note by its first text line
(skipping wiki-link-only lines, stripping `#`). The user asked for that line to become the title.

## Approach

- Migration `0015_note_titles_from_content`: a `DO` block over notes whose title still matches
  `^new note \(\d+\)$` (trashed rows included). Skips blank, reference-only (`[[…]]`, `![…](…)`,
  `![[…]]`) and structural-only (fences, rules, bare HTML) lines. A heading or a plain paragraph of
  at most 60 characters is **moved** (removed from the body with the blank lines after it). A list
  item, quote, table row or longer paragraph only lends a 60-character word-boundary excerpt with
  list/task/quote markers stripped, so document structure survives. `/` becomes `-` because title
  paths are folders. Duplicates get ` (2)`, ` (3)`… in created_at order. Runs under
  `twozero.sync_write = 'on'` so `updated_at` (LWW) is untouched; the 0014 trigger stamps a new
  `sync_revision`, so desktop and mobile pull the new title and body on their next sync with no
  client change. The down file is a no-op: the lift is not reversible.
- Rehearsed on a copy of the real desktop SQLite (66 rows) in a throwaway Postgres before shipping.

## Outcome

- `go vet ./...` clean; `go test ./... -count=1` with `TEST_DATABASE_URL` against a unique
  `docker-compose.dev.yml` project: connections, googlesync, notes, shared, sync all green,
  including the new `TestNoteTitlesFromContentMigration`. Stack removed with `down -v`.
- The migration runs on the next `twozero-api` deploy; no client release is required.
