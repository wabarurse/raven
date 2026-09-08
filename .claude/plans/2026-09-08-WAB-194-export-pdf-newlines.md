---
id: WAB-194
date: 2026-09-08
primitives: [note-pdf-export, markdown-to-html, electron-main-test-hooks]
builds_on: [WAB-178]
gotchas:
  - "The PDF's markdown renderer (desktop/src/renderer/src/lib/exportNotePdf.ts) is hand-rolled, not a library: paragraph and blockquote lines were joined with a space (CommonMark soft-break semantics), which is the whole bug. The editor shows every newline as a line, so the export must too."
  - "To e2e the export, stub `dialog.showSaveDialog` and `shell.showItemInFolder` from `app.evaluate` in the main process: the bundled main code calls them through the electron module object at call time, so reassigning the properties works and the real hidden-window printToPDF still runs. Without the stubs a headless run blocks forever on the native save sheet and then opens Finder."
  - "pdfjs-dist 6.x is already a desktop dependency; `import('pdfjs-dist/legacy/build/pdf.mjs')` works from a Playwright spec under Node. In v6 `destroy()` lives on the loading task, not the document. Group text items by `transform[5]` (baseline y) to read the PDF back as visual lines."
  - "e2e/google-connect.spec.ts 'Settings flips to Connected by polling' is load-sensitive on this machine regardless of branch: it failed three times while Docker builds / another project's Playwright run were competing for CPU (once 'Received 2, expected >= 3 requests in 15s', once the app window closed mid-test) and passed on an idle machine on this branch (13.1s) and on main. Untouched here; run test:e2e with nothing else building."
  - "In zsh, `L=\"docker compose …\"; $L build` is NOT word-split (exit 127 'no such file or directory'); run the CLAUDE.md compose loop under bash or use `${=L}`."
---

# WAB-194 — export pdf doesnt show new lines

Linear: https://linear.app/wabarurse/issue/WAB-194
Branch: `feature/WAB-194-a`

## Context

"Export PDF" on the desktop Notes screen builds a print-ready HTML document from the note's
markdown (`exportNotePdf.ts`) and hands it to the main process, which renders it in a hidden
BrowserWindow with `printToPDF`. The ticket: a note typed as `hello1⏎hello2` came out as the
single line "hello1 hello2".

Cause: `markdownToHtml` accumulates consecutive non-blank lines into one paragraph and flushed
it with `paragraph.join(' ')`; the blockquote branch did the same with `quote.join(' ')`. That is
CommonMark's soft-line-break rule, but the notes editor (CodeMirror) renders every newline as its
own line, so the PDF silently disagreed with what the user sees.

## Approach

Smallest change that makes the PDF match the editor: a `renderLines()` helper renders each line
of a paragraph/blockquote run through `renderInline` separately and joins them with `<br />`.
Rendering per line keeps inline patterns (emphasis, links, code) from spanning a break, and the
existing `escapeHtml` still runs on every line before the `<br />` is inserted, so the output
stays safe HTML. Blank lines still start a new `<p>`; headings, lists, fences and rules are
unchanged. `markdownToHtml` and `buildNoteHtml` are now exported so they can be unit-tested.

## Files

- `desktop/src/renderer/src/lib/exportNotePdf.ts` — `renderLines()`; paragraph + blockquote use
  it; two functions exported.
- `desktop/src/renderer/src/lib/exportNotePdf.test.ts` — new, 8 vitest cases: the ticket
  example, three-line paragraph, blank-line paragraph split, CRLF, blockquote, no stray break
  before a heading/list, inline formatting per line, and `buildNoteHtml` end to end.
- `desktop/e2e/export-pdf-newlines.spec.ts` — new Playwright spec against the built app.

## Outcome

Shipped the fix plus a unit test and an e2e spec. TDD order was kept: the unit test went red on
the unexported functions, then red for the real reason (`<p>hello1 hello2</p>`), then green.

Verified in the running app (headless, built `out/`, isolated userData dir, stub API on :8080):
the e2e spec opens Notes, clicks "+ New", types `hello1 <token>`, Enter, `hello2 <token>`,
waits for SQLite to hold the two-line note, stubs the save dialog to a temp path, clicks
"Export PDF", waits for the "Note exported as PDF" toast, then reads the PDF with pdfjs and
asserts the two lines are consecutive separate lines and never one glued line. The spec was
proven to fail: with the `join(' ')` restored it reported the PDF as the single line
`hello1 wab194-… hello2 wab194-…`, exactly the ticket's symptom; it passes with the fix.

Verification loop (repo root, 2026-09-08): `npm run typecheck` 0 errors · `npm test` 9 files /
82 tests green · `npm run test:e2e` 8 tests: the new spec green in every run (5/5); the pre-existing
google-connect polling spec flaked under machine load and passed alone on an idle machine (see gotchas) · `go vet ./...` clean, `go test ./...`
3 packages ok · docker: `backend/docker-compose.local.yml`, `backend/docker-compose.yml` and `docker-compose.dev.yml`
each built, came up `--wait` healthy (unique `-p`), the two API stacks answered `/health` with
`{"data":{"status":"ok"}}`, and all were torn down with `down -v --remove-orphans`.

Not proven: a human did not eyeball the PDF in a viewer (the spec reads text positions, not
pixels). Mobile has no PDF export, so nothing changes there. No backend change.
