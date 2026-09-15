---
id: heading-links
date: 2026-09-13
status: implemented-desktop-installed-mobile-install-pending
scope: note-heading-completion-labels-and-navigation
---

# Links to note sections

Use `[[Note title#Heading text]]` across notes and `[[#Heading text]]` within the current note. The link always uses one `#`, including headings authored with `##` or `###`. All six Markdown heading levels are supported. Heading syntax requires a space or tab after the leading hashes.

The previous implementation already resolved plain heading references, but hid their section name in the rendered label, indexed headings from text with inline code removed, and discarded navigation offsets in a split pane.

## Changes

- Typing `[[Note#` scopes suggestions to that note's sections and shows each heading level. `[[#` offers local headings. Note aliases and explicit `note:<id>` targets work as well. Section queries no longer offer to create a note named after the entire `Note#Heading` string.
- Note-only queries keep note suggestions separate from section suggestions.
- Unaliased links display `Note › Heading`, or just the heading for a same-note reference. Explicit aliases remain unchanged. Tooltip and missing-section state resolve the full target instead of only the note name.
- Headings retain words inside inline code, links and common formatting. Their offsets stay tied to the original Markdown, and a blank heading cannot consume the following paragraph.
- Missing sections show an error rather than silently opening a note at its previous position. Split-pane navigation preserves section offsets, including same-note jumps.
- Quick-switcher search resets its selected row with the query. Enter falls back to the first existing match if the previously selected index is stale, preventing accidental duplicate-note creation when the result list shrinks.

## Verification and delivery

- Desktop and mobile TypeScript passed.
- Unit/integration suite: 203 tests passed. New cases cover levels 1–6, formatted heading text, source offsets, heading suggestion scope, aliases, typed IDs and same-note queries.
- Built Electron coverage follows H1/H2/H3 links far down long notes and checks the saved cursor offset and scroller. It separately opens a heading in the split pane.
- The mobile WebView harness checks completion insertion, rendered labels, destination messages, local heading suggestions and missing-section errors. This is not a physical iPhone test.
- A deliberately incorrect `offset + 1` assertion failed against the real heading offset, then was restored.
- Backend vet and tests passed.
- Signed desktop package passed signature verification. Installed `/Applications/TwoZero.app` and packaged `app.asar` hashes match: `e61ac5f18a91be500c76b8ebcedd607e09a9a153e11212a5b3f8b9c1bbb3cd43`. Both contain the heading fix and preserve the configured production API origin.
- Signed iOS Release build succeeded. Editor build ID: `19913d57f9a6`. Installation attempt failed with `kAMDMobileImageMounterDeviceLocked`; the physical iPhone must be unlocked for installation. The user has been asked. No successful iPhone installation or physical heading-link validation is claimed.

The complete suite exposed an intermittent duplicate `Beta` in the compact-workspace spec. Quick-switcher Enter previously treated an out-of-range selected index as “no match” and created another note; the selected-row reset and fallback above address that path. The suite also passed against an ephemeral loopback API, separate from any running backend. Final post-fix verification is recorded below.

Final post-fix verification: root TypeScript passed; all 203 unit tests and all 30 end-to-end tests passed using the normal root commands; backend vet/tests passed. The final desktop build was signed, installed, and reopened successfully. Mobile TypeScript and the signed Release build passed; physical iPhone installation remains pending unlock.
