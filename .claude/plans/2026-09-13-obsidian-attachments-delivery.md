---
id: obsidian-attachments-delivery
date: 2026-09-13
status: implemented-installed-device-ui-verification-pending
scope: images-pdfs-in-desktop-and-mobile-notes
builds_on: [obsidian-attachments-audit]
---

# Image and PDF attachment delivery

Implements the core attachment work from [the Computer Use audit](2026-09-13-obsidian-attachments-audit.md). The historical audit describes the old installed apps; this document describes the replacement implementation. The target is the same simpler Obsidian-style notes experience, using TwoZero's existing database, sync queue, graph, and other features.

## Delivered behavior

| Area | Implementation |
| --- | --- |
| Import | Desktop note menu has **Attach files** and **Reuse attachment**, alongside existing paste/drop. iPhone Photo and File actions support multiple items. The native picker runs after the menu's dismissal callback on iOS; Android uses an unanimated menu and starts after its hidden state commits. Cancellation is silent; partial successes are inserted together and failed names remain visible for retry. |
| Local rendering | Both embedded and expanded previews resolve the same original by stable file ID. SQLite's stored extension determines the cache path, so renaming a display label does not break the original. Missing cached data downloads on demand with a retry action. Concurrent previews share the bytes/object URL and release them when closed. |
| Offline editing | File and note queries/mutations explicitly run while offline. Imports, renames, edits, and export flushes write locally and queue sync. The previous default query-network mode could pause these operations indefinitely in airplane mode. |
| PDF reader | One bundled PDF.js reader on both platforms replaces native/browser iframe differences. It has continuous pages, page count and jump, previous/next, zoom/fit width, text selection, search across pages, outline, password entry, and original-file sharing. The inline preview opens an expanded reader at the same page. |
| File navigation | Attachments appear in the Notes explorer and filename search; a reuse picker inserts an existing file. Completion offers file links. File nodes open from graph/global entity navigation. Mobile has a dedicated `files/[id]` route; desktop has a file view. Metadata can be renamed without rewriting note references. |
| Stable PDF references | Copy a page link or selected quotation as `[[file:<id>#page=2&selection=...&text=...|label]]`. The stored selection uses text offsets within its page. Opening resolves the current file metadata and restores the page/selection. Typed `![[file:<id>...]]` embeds are also supported. |
| Image interaction | Inline sizing keeps the existing `|width` / `|widthxheight` notation and resize handle. Expanded images support mouse/trackpad zoom, touch pinch, pan, explicit double-tap, keyboard controls, and sharing. Closing restores focus to the note. |
| Export/share | Note export embeds image bytes, preserves width, and renders a snapshot of the PDF page currently shown plus a link to the original. It does not merge every page of each attachment into the note export. Mobile prints the self-contained HTML through Expo Print, then presents the native share sheet. Sharing an original uses a temporary file with the display filename and cleans it up afterward. |
| Resource use | PDF pages render near the viewport. Distant canvas/text layers are discarded; each canvas has a pixel limit. The WebView asks the native cache for each active attachment instead of serializing every embedded file on every keystroke. |

The reader retains page/zoom while navigating within the current app session. Stable page/selection links work independently of that memory. Search reports matching **pages**, with next/previous page navigation; it does not claim an exact occurrence count or OCR scanned documents.

## Validation and evidence

- SQLite integration tests cover immediate offline bytes, rename without moving the original, retry after a failed download, and one download shared by concurrent readers.
- The built Electron test imports the real synthetic PNG and two-page PDF through the file input while offline, reads/selects/searches pages, follows the outline, reuses and renames files, reopens a copied quote link, and verifies self-contained export images and PDF snapshot/link markup.
- The generated mobile HTML runs at 390 × 844 with the native message bridge emulated. Tests exercise offline rendering/search, copy/share requests, one byte transfer, and real browser touch input for pinch/pan/double-tap. This is not a physical iPhone test.
- The new image-width assertion was deliberately inverted to 1201 pixels. It failed against the actual 1200-pixel fixture, then was restored.
- Existing image resizing, mouse zoom, native Copy Image, notes, graph, handwriting, and PDF newline regression specs remain in the full suite.
- CocoaPods includes the SDK-matched Expo Clipboard and Expo Print dependencies. Both unsigned and signed iOS Release builds have succeeded; final package checks are recorded below when complete.

Screenshots from the automated applications:

- [Desktop reader](assets/2026-09-13-attachments-implementation/desktop-pdf.png)
- [Phone-width reader in the WebView harness](assets/2026-09-13-attachments-implementation/mobile-pdf-harness.png)

## Physical-device acceptance still pending

iPhone Mirroring was checked during implementation and still requested the Mac login. The user was asked to unlock it. Do not mark these checks verified until they are exercised on the phone:

1. Photo and Files pickers visibly open after closing the note menu; cancel and multi-selection work.
2. An imported PNG/PDF appears immediately, remains readable offline, and opens correctly after app restart.
3. Pinch/pan/double-tap and text selection feel correct with physical touches; page links and sharing work in WKWebView.
4. Export opens the iOS share sheet and saves a PDF containing the images and visible PDF page.
5. Import/rename on one device, sync through the real server, then reopen the same attachment/page link on the other device without creating an unexpected conflict.

Large-file hardware stress, unusual PDF codecs/fonts, and OS-specific share destinations have not been certified by the small synthetic fixture. The implementation limits active canvases and avoids per-keystroke file transfers, but no universal file-size or performance guarantee is implied. Plugins, PDF annotation authoring, Canvas/Bases, and full filesystem-vault compatibility remain outside this pass.

## Final verification

- Desktop TypeScript: zero errors.
- Unit/integration tests: 28 files, 201 tests passed.
- Full built-Electron suite: 27 tests passed, including the final repeat after the export-sizing adjustment; zero skips.
- Mobile TypeScript: zero errors.
- Backend `go vet ./...` and `go test ./...`: passed after the final E2E run.
- CocoaPods installed successfully; `Podfile.lock` matches `Pods/Manifest.lock`.
- Signed iOS Release build succeeded and was installed on Richard’s iPhone as `com.wabarurse.twozero2` through `devicectl`.
- Mobile editor bundle: `ec191eab6d6a`. Installed native JS bundle SHA-256: `2585f6cac4aa9898cf074e26d670b7e05dc2d9e6cd851e30969bd3b3dcebb860`; the final signed bundle contains the matching editor build ID.
- Signed desktop package built successfully and passed a separate real-PDF-import smoke check using an isolated user-data directory. Test fixtures/results are excluded from packaged apps.
- `/Applications/TwoZero.app` was replaced with the complete new bundle, signature-verified, and reopened. The installed and packaged `app.asar` hashes match: `7ebba493b30675405b0dbf219f04cd5f88037706027035602b9ed3bdedf0b6be`.
- Previous desktop app backup: `/var/folders/vd/hnlbyr197798mph8w9jmp43w0000gn/T/twozero-before-attachments-cpk5jex9/TwoZero.app`. The existing API origin and user-data location were preserved.
- Physical-device UI acceptance remains pending the Mirroring unlock described above. Installation success is not a claim that the native pickers/share sheets have been exercised.
