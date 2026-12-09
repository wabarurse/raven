---
id: plan-ravenh-scan-pages
date: 2026-12-09
status: built on branch ravenh-scan-pages (a reviewer merges it into ravenh-pen-zoom-eraser-touch, the PR #144 branch); written without a build or test run, the reviewer runs everything; the document scanner itself needs a real iPad camera
builds_on: [feat-ravenh-app, plan-ravenh-goodnotes-feel]
---

# ravenh: scan paper pages

Owner (2026-12-09, verbatim):

> is there a way to scan handwritten pages, is there a library in swift that does all the heavy listing already?
>
> can you add that to the hnotes improvments pr, along with everything else. just add a scanned pages section with all the (images? pdfs? what are the scanned pages?)
>
> then we also need a button on the tool bar to import a scanned page.

## What was built

- **Scanner**: Apple's VisionKit `VNDocumentCameraViewController` (edge detection, straightening, several pages
  per session). No third-party code. A scanned page is an image (one JPEG per page, not a PDF).
  `NSCameraUsageDescription` is in `Info.plist` in the voice of the photo one.
  `Scans/ScanSource.swift`: protocol `ScanSource` (`isSupported`, `scan()`), `DocumentCameraSource` (VisionKit,
  presented full screen over the top view controller) and `GeneratedScanSource` (UI tests).
  `-RAVENH_FAKE_SCANS 1|unsupported` (Debug + `-RAVENH_UI_TEST` only) picks the generated source: two numbered
  paper pages per scan, or "no camera". The simulator has no camera (`isSupported` is false), so where scanning
  is unsupported the scan buttons put "this device can't scan documents: it has no camera." on screen.
- **The pool** (`Scans/ScanStore.swift`, owned by `AppModel.scans`, a `ScansModel`): JPEG 0.85 files in
  `Documents/scans/<id>.jpg`, longest side capped at 2200 px (≈ 200 dpi on Letter; the PDF import rasterises at
  150 dpi = 1650 px, so a scan is at least as sharp as an imported PDF page), and the index
  `Documents/scans/index.json` (id, session time, page number in the session, pixel size). Newest session first,
  a session's pages in page order.
  **Storage choice: a JSON index, not a table in hnotes.db.** The pool must stay out of the synced schema; a
  table would need a migration + `SCHEMA_REPAIRS` entry for something that never syncs, and the file sits with
  the images it lists (`-RAVENH_RESET` wipes both). Images are written before the index names them; a launch
  drops index entries without a file and deletes unlisted `.jpg`s (a crash between the two). No server, wire
  format or backend change.
- **Library place**: `ListSection.scans` ("scanned pages", icon `scan-line` after bookmarks in the header).
  `Scans/ScannedPagesView.swift`: thumbnail grid (through `BlobThumbnail` / `ThumbnailProvider`, decoded off the
  main thread), a "scan" button in the header, the empty line, tap = the scan large (`ScanViewer`, over the whole
  screen), a corner trash that confirms before deleting. Deleting a scan never touches pages imported from it.
- **Notebook import** (`Scans/ScanImportSheet.swift` in `RavenSheetModifier`, `NotebookModel+Scans.swift`): the
  toolbar's **"+ scan"** sits right after "+ image" (before "+ pdf" and "export"). The sheet lists the pool with
  multi-select (numbered in the order chosen, which is the order the pages land), a "scan new" row that opens the
  scanner and selects what was scanned, and "add n pages". Import writes each scan to a PNG (as
  `HnotePdf.rasterize` does) and calls `HnoteRepo.importPdf(hnoteId, pageImages:, atPosition:)` — the new
  `atPosition` parameter inserts after the current page instead of appending — so each page has
  `background.png` under the Blobs key, is dirty / `background_dirty`, syncs and exports like a PDF page, and can
  be written on. The scan stays in the pool. The first new page becomes current.
- **Infinite notebooks** refuse `addPage`: there the sheet's button reads "place n scans on canvas" and each scan
  is placed as an image through the image tool's path (`NotebookModel.addImage`, now with `widthFraction` and
  `nudge` parameters; scans land 0.8 of the canvas wide, nudged so they do not sit exactly on top of each other).
- Look: `Theme` tokens only, Lucide `scan-line` added to `UI/Lucide.swift`, `.raven` button style (no press
  highlight), lowercase labels, an accessibility identifier on every new control (`scans-section-button`,
  `scan-button`, `scan-thumb`, `scan-delete`, `scan-viewer`, `scan-viewer-close`, `scan-viewer-delete`,
  `scans-empty`, `scan-notice`, `import-scan-button`, `scan-new-button`, `scan-pick`, `import-scans-button`).

## Tests

- `ravenhTests/ScanStoreTests.swift`: the pool (add, JPEG, cap, newest-first order, delete removes the file,
  index survives a relaunch and heals after a crash, a failed add leaves nothing, nothing in hnotes.db) and
  `ScansModel` (scan, cancel, no camera, failure, delete, the generated source).
- `ravenhTests/ScanImportTests.swift`: N scans → N pages after the current one, each with a background file and
  dirty flags, the pool unchanged; the same scan twice; delete after import; infinite notebooks get images.
- `ravenhUITests/ScanTests.swift`: scan from the library section, the section lists it, tap shows it large,
  delete (and relaunch), unsupported says so, import from the notebook toolbar adds a page and keeps the scan,
  "scan new" in the sheet selects and imports what was scanned.

## Not verifiable here

Only a real iPad camera shows VisionKit's scanner itself: the edge detection, the capture flow, the permission
prompt, how a real scan looks at 2200 px, and presenting over the app's overlay sheets.

## Owner to confirm

- The pool holds the scans on this iPad only (they do not sync); only imported pages sync.
- A scan is capped at 2200 px on its longest side, JPEG 0.85.
- "+ scan" sits beside "+ image" in the notebook toolbar.
- On an infinite notebook the same button places scans on the canvas as images.
