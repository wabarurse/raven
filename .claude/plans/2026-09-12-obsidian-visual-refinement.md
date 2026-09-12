---
id: obsidian-core-visual-refinement
date: 2026-09-12
status: desktop-verified-mobile-device-pending
scope: desktop-and-mobile-notes-appearance
baseline_commit: 9a488e9398f004e4da4db840d722a074d22a2d5a
builds_on: [obsidian-core-notes-parity]
reference: Obsidian 1.13.7 default dark appearance on macOS
---

# Obsidian visual refinement

The user rejected the previous implementation's appearance. This pass replaces the generic feature shell in Notes and Graph and validates actual appearance, in addition to functional tests. The broader audit and remaining feature limits live in [the core parity plan](2026-09-12-obsidian-desktop-parity.md).

## Computer-use evidence

Reopened Obsidian's existing synthetic audit vault using Computer Use. Examined the file explorer, single note pane, Source/Live Preview, note menu, global graph and its Filters/Groups/Display/Forces panel, and keyboard quick switcher. Inspected the installed TwoZero app: the previous implementation was running, so the visible mismatch was attributable to its layout, not just an old binary.

The initial TwoZero screenshot showed two wide sidebars, tall dated note rows, a full-width row of text actions, separate mode and formatting rows, and mismatched blue-gray editor surfaces. The reference has a narrow ribbon, compact file rows, integrated tabs and small icon controls around a charcoal writing surface.

Reference screenshots captured locally: `/tmp/twozero-obsidian-note-reference.png` and `/tmp/twozero-obsidian-graph-reference.png`. Reference window was approximately 984×768. These are visual references, not a claim that CSS dimensions were extracted from Obsidian.

iPhone Mirroring initially reported the phone in use. Reconnect reached the Mac login lock. The user was asked to unlock it; no password was accessed or entered. `xcrun devicectl list devices` reported no devices. Fresh physical-phone visual validation and installation remain unavailable until those conditions change.

## Differences addressed

| Area | Previous TwoZero appearance | Revised implementation |
| --- | --- | --- |
| App shell | Wide labeled app sidebar plus separate feature sidebar | 42px icon ribbon retaining all TwoZero destinations; notes-specific workspace |
| Explorer | Notes heading, persistent search/sort controls, dated cards and dividers | 280px explorer, Files/Search/Bookmarks tabs, compact 26px rows, expandable nested title-path folders, icon actions, bottom workspace footer |
| Note controls | Several stacked toolbars with text buttons | 38px tab strip and 36px navigation row; reading toggle and overflow menu; optional formatting toolbar |
| Writing surface | Blue-gray background, mixed colors and oversized headings | Charcoal #1e1e1e, neutral #dadada text, 700px readable column, title/body alignment, 16px body, restrained headings and purple links |
| Rich formatting | Cramped callouts, duplicate task bullet, blue table header | Padded callouts, one task checkbox marker, neutral tables, quieter transclusions; table operations reveal on interaction |
| Quick switcher | Generic modal list without arrow navigation | Compact 680px panel, highlighted keyboard selection, Arrow Up/Down, Enter, Shift+Enter creation, Escape and shortcut hints |
| Graph | Full-height fixed settings column and black canvas | Charcoal canvas, floating collapsible panel, switch controls, grouped settings, neutral note nodes and restrained labels; all-item graph retains entity symbols |
| Mobile note | Text labels/glyphs in multiple navigation rows | Centered note breadcrumb, native iOS SF Symbols, six compact bottom actions, larger inline title, same refined editor and formatting icons |
| Mobile files/graph | Dated rows and persistent graph control strips | Compact file list with search/bookmark tabs; graph search and saved views moved into settings, leaving more canvas space |

TwoZero branding and access to the rest of the platform remain. This is a visual and interaction refinement, not a filesystem-vault conversion. Folder operations still use note title paths. iOS icons use the already-installed Expo UI native module; other platforms retain a text-icon fallback.

## Acceptance record

- `make link-deps`: completed, no dependency installation.
- Desktop typecheck: zero errors. Vitest: **25 files, 191 tests passed**, no unhandled errors.
- Final built Electron E2E: **24 passed, zero skipped (57.1s)**. The new test covers file-tree collapse/reopen, keyboard selection in the quick switcher, optional formatting with selection/undo, a 42px rail, 280px explorer, and title/body alignment after resizing to 984×768. Existing persistence, links, graph, PDF, attachments, task and keyboard tests remain green.
- Intentionally changed the explorer-width assertion from 280 to 281: the test failed as expected, then the correct assertion was restored. The new resize assertion also caught a real flex-basis bug that removed the body's side margin at narrow widths; fixed and rerun.
- Backend `go vet ./... && go test ./...`: passed, cached results; no new container or DB-gated integration validation.
- Mobile typecheck: passed. Final iOS export: `/tmp/twozero-visual-ios-final`, Hermes approximately 10 MB, generated editor **990da0e7495a**. The export is not an installed phone build. Native touch/keyboard/accessibility and SF Symbol rendering remain physical-device acceptance items.
- Reviewed fresh screenshots at 1280×800 and 984×768; refined heading size, callout padding, table colors, duplicate task markers and narrow-width content alignment.
- `npm run build` produced the local unpacked macOS app. Closed the old installed app normally, preserved it at `/tmp/twozero-before-visual-refinement-20260912/TwoZero.app`, and installed the rebuilt app at `/Applications/TwoZero.app`. The installed and built `app.asar` hashes both equal `593408876a354825a24fcb61adcd2ea35003997cdf676dc34a4c8bbe8b6da8fb`. This is a local unsigned build, not a notarized release.
- **Computer Use on the newly installed app:** verified the file explorer and reading view, opened the local graph, clicked the visible `TZ Mobile Target` node and confirmed navigation, opened the quick switcher, and used Down/Return to return to the audit note. Inspected the compact note menu and Source/Reading transitions. Corrected the existing synthetic audit fixture's malformed table separator and block spacing; verified the rendered table, callout, link, math and persistence after leaving/reopening. User-authored notes were not edited.
- Installed-app screenshots: `/tmp/twozero-installed-notes-final.png` and `/tmp/twozero-installed-graph-final.png`. The Mac app is left open on `TZ Mobile Audit 2026-09-12` in Reading view.
- No `.env` created or modified. AGENTS.md remains symlink mode 120000. Unrelated `.DS_Store` and `.worktrees/` content remains untouched.

## Remaining differences

The Mac app now follows the observed Obsidian layout and styling, but is not certified pixel-identical. Its app ribbon retains TwoZero feature destinations; its inspector combines outline and references; inline title scrolling and all drag/resizing affordances are not full Obsidian replicas. File folders remain title paths rather than a filesystem vault. Mobile source is refined but the updated iPhone app cannot be installed or visually accepted while Mirroring is locked and no development device is connected.

## Subsequent core delivery

See [2026-09-12-obsidian-core-delivery.md](2026-09-12-obsidian-core-delivery.md) for scrolling inline titles, resizable panes, mobile Files/tabs/keyboard improvements, and cloud-sync correctness work. That record supersedes the related gaps and verification status above.
