---
id: ink-goodnotes-import
date: 2026-12-14
status: PR 10 (ink-engine-10-goodnotes-import, on ink-engine-8-app): decoder, converter, command-line tool, in-app import; dry run on the owner's math239 file
builds_on: [ink-engine]
---

# ink: Goodnotes backfill

Owner (2026-12-14): "here is a .goodnotes file ... can you see if you can convert it into a note into raven ink with all the strokes images etc? open the backfill
script in pr 10, i want to see this note as a dry run open in raven ink with all the content on the page."

## Modules (mobile/ink, Package.swift)
- `GoodnotesDecoder` (Foundation + Compression, no ink engine): `ZipArchive` (stored/deflate, CRC-32 checked), `ProtoMessage` (schema-less protobuf), `AppleLZ4`
  (`bv41`/`bv4-`/`bv4$`, the block by COMPRESSION_LZ4_RAW), `TplImage` (Goodnotes' self-describing record), `EventIndex` (kinds), `NoteLog` (the per-page item
  records), `ItemDecoder` strategies in an `ItemDecoderRegistry` (`StrokeItemDecoder`, `LineItemDecoder`), `GoodnotesReader`, `DecodeReport`.
- `GoodnotesImport` (decoder + InkCore + InkLibrary): `GoodnotesConverter` (one `ContentConverter` strategy per kind: stroke, line, image), `NotebookWriter` (the
  app's own `NotebookStorage` + `DirectoryAssetStore`, read back and checked), `ImportRunner`/`ImportCommand`/`ImportReportFormatter` (the tool), `LibraryImporter`
  (the app's import: prepare off the main thread, adopt into the library).
- `ravenink-goodnotes-import` (executable): `ravenink-goodnotes-import <file-or-folder> --out <dir>`. A dry run: writes packages under `--out` and prints a per-page
  report; no network, no library. `--into-library <dir>` also copies each notebook into an app library directory (local; the app's sync uploads it later).
  Exit 0 all converted, 1 a failure or any record type the decoder does not understand (nothing is written for that file), 2 usage.
- `GoodnotesFixtures`: builds small synthetic `.goodnotes` zips for the tests (no owner content in the repository). The owner's own file is read only by the opt-in
  test `GOODNOTES_FILE=<path> swift test --filter testRealFileWhenGivenByTheEnvironment`.
- App: the library's import button (`.fileImporter`) and Files "open in" (`.goodnotes` document type), `GoodnotesImportModel`. Launch flags for the dry run:
  `-RAVENINK_IMPORT_GOODNOTES path`, `-RAVENINK_OPEN title`, `-RAVENINK_PAGE n`, `-RAVENINK_CAMERA "x,y,zoom"`.

## The format, as read from the owner's file (Goodnotes publishes none)
- A zip: `index.events.pb` (the object log), `notes/<id>` (one per page), `attachments/<id>` (files), and derived data (thumbnail, `search/`, `index.*.pb`).
- `index.events.pb` = length-prefixed records `{1: id, K: object}`. K: 2 paper (size in field 8, attachment in 4), 6 attachment, 10 reading position, 30 properties,
  31 title, 54 page (paper in 3, order key in 4: a fractional-index string compared as text), 56 page removal marker, 102 note, 103 attachment link, 104/105
  handwriting-search units.
- A page's note is `notes/<page id with its last byte + 1>`: pairs of records (descriptor, item). The file order is a hash order; an item's place in the page's z-order
  is item field 7 > 1 > 1 (left out when 0). An erased item stays in the file with a deleted flag (descriptor field 3 / item field 14): a tombstone.
- An item's payload is Apple LZ4 around a tpl image. Class 1 = `PVariableWidthStroke`: format `vA(v)A(u)A(u)A(v)A(v)A(u)A(u)A(u)A(u)A(v)` = version 2, commands (0
  moveTo, 1 quadTo), moveTo (x, y, r), quads (control x, y, r, end x, y, r), then the precomputed outline (not read). That is ravenink's own stroke model, so the
  conversion is a uniform scale. Colour = item field 4 (four floats). **Item field 6 = a move offset (x, y)** that Goodnotes keeps instead of rewriting the points
  of a lasso-moved item (found because strokes moved by it lay on top of the text they were moved away from); it is added to every point.
- No class number + format `vuA(v)A(S(uu))A(S(uuuu))vA(f)` = a straight line; its two points and width are in item field 9 (1: two points, 15: width). A fountain pen's
  largest radius is 0.85 x the pen's width, which is how the line's width is read as the pen's (radius = width / 2).
- Paper: the Goodnotes template papers are PDFs (`attachments/`), one per document. The page's size is the paper's (the owner's: 1122 x 1452 for a 612 x 792 PDF).

## Mapping
- Page: PDF paper -> a ravenink PDF page of the same file (stored once, by SHA-256), size = the PDF page's size in points; plain paper -> a custom paper of the page's colour.
- Ink and paper are scaled together by (PDF width / Goodnotes width) = 0.5455 for the owner's pages, so a stroke keeps its proportion to the page and the
  pen's default width is of the same size as before; `--keep-units` keeps Goodnotes' numbers.
- Strokes -> strokes (colour to the exact byte, alpha kept), lines -> round-capped strokes, z-order kept, tombstones and empty items dropped, pages in the
  Goodnotes trash left out (`--include-removed-pages` keeps them), pictures -> picture items (centre, width, turn, crop; the file in the assets).
- Not in the owner's file, so unproven: pictures, text boxes, other shapes, stickers, links, audio. The decoder reports any item it has no decoder for as an
  unparsed record type (non-zero exit, nothing written) rather than dropping it; the converter's picture path is tested on synthetic models only. Ravenink draws
  pictures under the ink, so a picture Goodnotes had above some strokes would change place.
- Unknown: which page of the paper PDF a page uses (the PDF has two pages, the grid and a blank; page 0 matches the thumbnail), what item field 6's sibling
  fields mean, and the highlighter / other pen classes (none in the file).

## Review (opus, 2026-12-14)
- Width: Goodnotes' own precomputed fill outline (the payload's outline points) lies at 1.000 x the node radius from the centre line (median over 105k
  points of page 1; p5 0.996, p95 1.10 at caps), so the stored number is a radius and ravenink's swept circles of that radius draw the same weight. Every
  stroke keeps its per-node radius (only 8 of 5,000 are flat). All 5,000 strokes are alpha 1 (no highlighter in the file).
- Trashed pages: the removal record (kind 56) holds a register in field 3 (value 1 = in the trash). The decoder now reads the value (last record wins), so a
  page taken back out of the trash is kept. The owner's two trashed pages say 1, every one of their items is flagged deleted, and neither has a search entry.
- A page id with two records, a paper whose fields 5/6 are not 1 (they may pick another page of a multi-page PDF), and an item whose field 6 holds more than
  the x, y move (a lasso turn or resize) are now unparsed: the run fails instead of drawing wrong. Items sharing a z place are ordered by its second number.
- The note of a page whose last byte is FF is also looked for with the carry. The zip is kept memory-mapped (no copy of the whole file), and a stated
  size DEFLATE cannot reach is refused before its buffer is allocated.
- App: the import's progress and result show over whatever is in front (a Files "open in" can arrive while a notebook is open); a Files Inbox copy is
  removed once read. Re-importing the same file adds a second notebook (no de-duplication); an import cannot be cancelled (the owner's file takes 0.1 s).
- Test: `PictureAndPDFTests`: a picture (turned, cropped) under ink and two pages of one PDF (portrait, landscape) through converter, writer and reader.
