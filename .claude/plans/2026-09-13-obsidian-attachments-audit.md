---
id: obsidian-attachments-audit
date: 2026-09-13
status: desktop-audited-mobile-partial-awaiting-mirroring
scope: core-image-pdf-notes-experience-desktop-and-iphone
builds_on: [obsidian-core-delivery, obsidian-core-visual-refinement]
implementation_status: implemented-in-follow-up-delivery-with-device-ui-verification-pending
---

# Images and PDFs: Obsidian versus TwoZero

Implementation follow-up: [attachment delivery and validation](2026-09-13-obsidian-attachments-delivery.md). The observations below are the historical audit of the previous installed builds.

The target remains a simpler Obsidian-style notes, graph and everyday interface on desktop and iPhone, with TwoZero's local-first cloud sync and other features retained. This audit concerns importing, embedding, opening, reading, linking, resizing and exporting images/PDFs. Plugins, Canvas, Bases, handwriting and PDF annotation authoring are outside this pass.

TwoZero already supports desktop image/PDF paste, image resizing, zoomable previews and a functioning desktop PDF reader. The largest observed problems are an image that fails on initial insertion but works after reopening, mobile attachment insertion failures, and differences between the desktop reader and the mobile WebView path. Obsidian also treats attachments as navigable vault files, with PDF page/selection links; TwoZero's Notes file explorer currently lists notes only.

## Evidence and limits

- **Observed** means operated through Computer Use against the installed application. Mobile observations used the physical iPhone through iPhone Mirroring, not a simulated viewport.
- **Source** means the behavior or implementation was inspected in this checkout. It is not a substitute for device acceptance.
- **Pending** means not successfully exercised. A missing observation is not proof that Obsidian lacks a feature.
- Desktop Obsidian window reports **1.13.7**, using the synthetic `TwoZero Desktop Audit 2026-09-12` vault.
- Installed `/Applications/TwoZero.app` matches the packaged `desktop/dist/mac-arm64/TwoZero.app`: `app.asar` SHA-256 `96fdad76cc71de17046fda6db491e4fa22d9e22f994610b8732a0ba11c37eb54`. The installed desktop app was cleanly quit/reopened once to recover an inaccessible window; no binary was replaced.
- The TwoZero iPhone note menu displayed `TwoZero development (dev) · editor 9c793fd803ea`. This identifies the observed editor bundle, not a verified native release version. Obsidian's mobile version has not yet been recorded.
- Mirroring disconnected during the mobile viewer checks with **iPhone in Use**, then required the user's Mac login. The remaining phone checks below are pending; the audit must not be represented as full mobile acceptance.
- Synthetic fixture: a 1200 × 800 labeled PNG and a two-page Letter PDF with selectable text, outline entries, an image and unique search tokens `aurora-on-page-1` / `aurora-on-page-2`. Both PDF fixture pages were rendered and visually inspected before use.
- Obsidian desktop attachments were imported using **Insert → Insert Attachment**. Its synthetic reference Markdown was subsequently normalized as a fixture file. On iPhone, the three-file fixture folder was copied using **Files → iCloud Drive → Copy → On My iPhone → Obsidian → wabarurse's vault → Paste**, then opened in Obsidian. This verifies Files-based import, not the in-editor picker.
- TwoZero desktop imported both files by copying them in Finder and pasting them into the synthetic note. The note was originally created on the phone, then opened and renamed on desktop. Only audit notes/files were edited.
- Some early text entry through Mirroring lost characters or stayed in the title. Those automation/input artifacts are not classified as confirmed product defects.

## Observed comparison

| Workflow | Obsidian desktop | TwoZero desktop | Obsidian iPhone | TwoZero iPhone |
| --- | --- | --- | --- | --- |
| Add attachments | Insert Attachment opens the native file picker; PNG/PDF imported successfully | Finder copy + note paste imported PNG and PDF together | Copying a folder into the vault through iOS Files succeeded; explorer found all three files | File action attempted twice; no picker appeared and an error eventually appeared. Photo action also returned without a picker. Retest after native modal dismissal is required |
| Attachment organization | PNG and PDF appear alongside Markdown files, with type indicators; selecting PDF opens it as a file view | Notes explorer contains the reference note and conflict copy, but no attachment rows | Folder tree shows PDF, PNG and Markdown separately | Existing Notes drawer is note-based; new fixture navigation pending |
| Inline images | Image renders in Live Preview; normalized `![[Attachment Audit Image.png\|320]]` fixture uses a specified width | Initial paste displayed `Failed to load`; reopening the note rendered the same file | `![[Attachment Audit Image.png\|240]]` rendered at constrained width without distortion | New synthetic image delivery/viewer pending |
| Image sizing | Width is represented in the image embed; zoom affordance is separate from source editing | Dragging the lower-right handle changed Markdown to `![Attachment Audit Image.png\|346](...)` | Width from Markdown respected; touch resize not tested | Touch resize not tested |
| Image viewing | Zoom icon opens a dark overlay with filename and close control | Clicking the image opens an overlay; + changed 100% to 125%; reset and close controls present | Tap in editing selected the image block and exposed the source-edit control; after switching to reading, tap opened a filename/close overlay | Pending on synthetic image |
| Copy/save image | Additional context/save workflows not exhaustively exercised | Right-click image preview exposed **Copy Image**; clipboard image dimensions were not reverified in this pass | Right-click in the overlay did not expose a menu through Mirroring; this does not establish physical long-press behavior | Pending |
| Inline PDF | Integrated viewer: page field/count, zoom, sidebar, display options and open action; PDF text accessible | Embedded Chromium PDF viewer: page number/count, zoom, fit, rotate, thumbnail/outline sidebar, download and print | The synthetic note rendered PDF page 1 and the familiar compact viewer toolbar | At audit start, an existing PDF embed was a large dark frame with filename and resize corner. Synthetic PDF delivery/reopen test remains pending |
| Expanded PDF | PDF opens as a normal workspace file view | Open preview launches a large overlay containing Chromium's PDF reader | Pending; Mirroring disconnected before completion | Pending |
| Page navigation | Entering 2 in the page field displayed page 2 | Entering 2 in the expanded viewer displayed page 2 | Page field visible; page-2 interaction pending | Pending |
| PDF search | Cmd+F found `aurora-on-page-2`, displaying **1 of 1 match** | Cmd+F while focused inside the expanded PDF did not show search; More actions offered two-page view, annotations, disabled Present and document properties | Pending | Pending |
| PDF references | Context menu on selected text offered Copy, Copy as quote, **Copy link to selection**; copied link includes page and selection coordinates | No note-aware page/selection copy action observed in the Chromium reader | A page-link fixture was imported; navigation still pending | Source inspection finds no equivalent attachment page/selection model |
| Note export to PDF | Export settings include filename title, page size, landscape, margins and scale. Actual export includes the PNG and a raster rendering of the PDF's first displayed page | Actual export includes the PNG at its width and a hyperlink to the original PDF, not a PDF-page preview | Not tested | No note Export PDF/Share action in the inspected note menu |

The exported PDFs were both rendered and visually inspected. Obsidian's output did **not** concatenate the full two-page attachment: the first PDF page appeared as a raster image on the second output page. TwoZero's output contained one image and a PDF hyperlink. Copy this visible-page behavior deliberately if desired; do not promise full-document merging.

Verified Obsidian syntax from the test note:

```md
![[Attachment Audit Image.png|320]]
![[Attachment Audit.pdf]]
[[Attachment Audit.pdf#page=2|Open page two]]
[[Attachment Audit.pdf#page=2&selection=6,14,6,20|Attachment Audit, page 2]]
```

Verified TwoZero representation after paste/resize:

```md
![Attachment Audit Image.png|346](https://<api>/api/files/<image-id>/content)
![📄 Attachment Audit.pdf](https://<api>/api/files/<pdf-id>/content "open:https://<api>/api/files/<pdf-id>/content")
```

Full filesystem-vault compatibility is not required for TwoZero. The useful behavior to preserve is a stable attachment identity that can be reused, renamed and opened from notes, search and graph, without exposing storage URLs as the primary interface.

## Reproducible issues and investigation leads

### A1 — Initial desktop image render can fail despite successful upload

**Observed:** Finder-copy the synthetic PNG and PDF, paste into the TwoZero audit note. PNG immediately displays `❌ Failed to load: Attachment Audit Image.png`; PDF renders successfully from `twozero-blob://local/.../original.pdf`. The note reaches Synced. Opening another note and returning makes the PNG render successfully. A reload workaround is not acceptable for the normal import flow.

**Source:** `shared/notesEngine/src/fileEmbedPreviewExtension.ts` resolves the image URL synchronously and replaces the wrapper contents on image error. Its PDF path separately checks cached original bytes. The lightbox receives the stable URL; during this audit the expanded desktop PDF used the API URL although the inline PDF used the local blob URI.

**Next:** Use the same cache-aware attachment resolver for inline images, inline PDFs and expanded views. Model loading/failure/retry explicitly. Refresh widgets when local bytes become available instead of leaving a permanent error wrapper. Verify original-file access offline in both inline and expanded views.

### A2 — Native mobile insertion fails before choosing a file

**Observed:** TwoZero → editable synthetic note → Note actions → File. The action sheet closed, no Files picker appeared, and the note displayed `Could not attach the file. Please retry.` Repeated File produced the same result. Photo also closed the sheet without showing a picker. No personal photo was selected.

**Source:** `mobile/src/app/notes/[id].tsx`, `attach()`, calls `setPanel(null)` and immediately presents the Expo picker while the containing React Native Modal uses a slide animation. Presentation timing is a plausible cause, **not a confirmed diagnosis**; the catch hides the underlying exception.

**Next:** Capture the real native error; present only after the note action sheet has finished dismissing. Handle picker cancellation separately from failure, retain insertion location, and use the shared Markdown serializer. Accept Photo/Files on the actual signed phone build, with the keyboard both open and closed.

Obsidian's paperclip action also failed to expose a visible picker during this Mirroring session, so the automation path needs a control retest. Obsidian's Files-based vault import did succeed. Do not infer that either app has no attachment picker.

### A3 — Desktop and mobile do not share a guaranteed PDF reading implementation

**Observed:** Desktop TwoZero renders with Chromium's built-in PDF reader. Its full-screen view nests that toolbar under TwoZero's own image-style zoom toolbar. Mobile initially showed a blank existing PDF frame; the synthetic reference still needs testing there.

**Source:** `fileEmbedPreviewExtension.ts` creates an iframe; `imageLightbox.ts` also creates an iframe and applies CSS scale/pan to the whole frame. Mobile's `NotesEngine.tsx` sends cached PDF/image bytes as base64 data URLs, consumed by `desktop/src/renderer/src/components/notes/mobileEntry.tsx`. Passing the same iframe markup to WKWebView does not prove the Chromium reader exists on iPhone.

**Next:** Own the PDF reader behavior on both platforms: page rendering, text layer, selection, page jump, search, zoom/fit and one clear toolbar. Retain the reader's page/zoom state when moving between embedded and expanded views. Decide the rendering implementation after checking native constraints; this audit does not prescribe an unverified dependency.

### A4 — Attachments need first-class navigation and note-aware references

**Observed:** Obsidian exposes attachment files in both desktop and phone explorers. TwoZero exposes note entries; a PDF is reached through its note embed/overlay. Obsidian's PDF selection link round-tripped into Markdown with page and selection coordinates.

**Source:** Desktop `NotesList.tsx` is built from notes. `shared/notesEngine/src/knowledge.ts` already extracts file-ID references for graph connections; `shared/graph/src/model.ts` and desktop `GraphScreen.tsx` already support attachment nodes and an Attachments filter. Those are existing capabilities, not work to recreate. Physical navigation from a graph attachment node to its viewer remains unverified in this audit.

**Next:** A small attachment catalog in the existing explorer/search, stable file-ID links, reusable embeds, rename-safe labels and a viewer route. Add page targets first, then quote/selection links. Open attachment nodes from the graph in the same viewer. Keep metadata and references in shared code; DOM and native presentation stay in their platform layers.

### A5 — Sync acceptance must cover attachment delivery, not just note text

**Observed:** The phone-created test note appeared on desktop. A conflict copy appeared after desktop rename/paste. This may reflect the open phone editor and desktop editing the same note; it does not establish data loss or a false conflict. The original continued to contain both attachment references. The image recovered on reopen.

**Next:** Inspect the original/conflict contents before classifying the conflict. Test a fresh note created only on desktop, wait for fully uploaded originals, open it on the phone, then reverse the direction. Repeat cached open while offline. Verify visible pending/retry states and that attachment content remains available after restart. Do not equate a Synced label with a demonstrated cross-device attachment result.

## Proposed implementation order

| Priority | Deliverable | Acceptance |
| --- | --- | --- |
| P0 | Reliable Photo/Files import on iPhone | Native pickers open after menu dismissal; cancel is silent; one/multiple supported files insert exactly once at the intended cursor; real errors have a retry path |
| P0 | Reliable local attachment rendering | PNG and PDF render immediately from cached originals on paste/import, without reopening; retry succeeds after a transient missing download; inline and expanded viewers work offline |
| P1 | Consistent PDF reader | Same page count, page jump, fit/zoom, text search and selectable text on desktop and physical iPhone; no blank iframe; no duplicate zoom toolbars; close returns to the same note position |
| P1 | Attachment navigation and page links | Reuse an existing attachment from notes; open its file view from explorer/search/graph; rename preserves references; `page=2` links land on page 2 on both devices |
| P1 | Mobile image interaction | Tap-to-view in reading mode; predictable editing/source access; correct aspect ratio; pinch/double-tap/pan tested with physical touches; close/share/save controls remain reachable |
| P2 | PDF quote/selection links | Copy quoted text with a stable note link back to its page/selection; reopen correctly after note rename, sync and restart |
| P2 | Export and OS sharing | Explicitly support sharing the original image/PDF and exporting a note; preserve image size; PDF embed exports a visible-page snapshot plus original-file link if matching the inspected Obsidian behavior |
| P2 | Larger-file/performance coverage | Long PDFs, large images, multiple attachments and repeated open/close remain responsive; loading and unavailable-file states are visible; avoid unnecessary full-file base64 duplication |

P0 reliability must land before cosmetic parity. Avoid broad new features beyond the notes/graph attachment flow.

## Remaining physical-device checks

- [ ] Record both native app versions/builds from their UI.
- [ ] Complete Obsidian PDF page-2 navigation, search, outline and page-link opening on the imported synthetic reference.
- [ ] Retry Obsidian paperclip/Files import now that the test files are locally available.
- [ ] Open the desktop-created TwoZero synthetic image/PDF on the phone after sync; inspect original versus conflict copy without deleting either.
- [ ] Test TwoZero inline/expanded PDF, page navigation, text/search, image overlay and return-to-note behavior.
- [ ] Retest Photo/Files import on the signed phone build and distinguish a native presentation error from Mirroring input limitations.
- [ ] Physical pinch/long-press/share, offline reopening, large-file behavior and phone-to-desktop attachment delivery.

Mirroring does not provide a verified multi-touch pinch gesture in the available automation API. A mouse drag or right-click is not evidence that physical pinch/long-press works.

## Evidence files

- [Obsidian desktop image overlay](assets/2026-09-13-attachments/obsidian-desktop-image-zoom.png)
- [Obsidian desktop PDF search](assets/2026-09-13-attachments/obsidian-desktop-pdf-search.png)
- [TwoZero first paste: image error and working PDF](assets/2026-09-13-attachments/twozero-desktop-first-paste.png)
- [TwoZero desktop image overlay](assets/2026-09-13-attachments/twozero-desktop-image-preview.png)
- [TwoZero desktop PDF overlay](assets/2026-09-13-attachments/twozero-desktop-pdf-viewer.png)
- [TwoZero phone file insertion error](assets/2026-09-13-attachments/twozero-mobile-file-picker-error.png)
- [Obsidian phone inline image and PDF](assets/2026-09-13-attachments/obsidian-mobile-inline-attachments.png)
- [Obsidian phone image overlay](assets/2026-09-13-attachments/obsidian-mobile-image-preview.png)
- Fixture and actual exported PDFs are under `output/pdf/`; their page renders were inspected under `tmp/pdfs/`.

This pass records observations and an implementation plan. No application code was changed, and no new feature is marked implemented by this document.
