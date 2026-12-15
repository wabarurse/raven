---
id: ink-goodnotes-import
date: 2026-12-14
status: PR 9a (ink-engine-9a-goodnotes-import, on ink-engine-8-app, before PR 9 deletes ravenh): the in-app Goodnotes import (decoder, converter, Import button, Files "open in", several files at once). The one-time server backfill and the Mac command-line tool are a separate, unmerged branch (ink-engine-10-goodnotes-import, PR 10).
builds_on: [ink-engine]
---

# ink: Goodnotes import (in the app)

Owner (2026-12-14): "here is a .goodnotes file ... can you see if you can convert it into a note into raven ink with all the strokes images etc?" and "the import button is
meant to be merged, the script is not ... added to the current 9 pr stack ... before the deleting hnotes app."

## Modules (mobile/ink, Package.swift)
- `GoodnotesDecoder` (Foundation + Compression, no ink engine): `ZipArchive` (stored/deflate, CRC-32 checked), `ProtoMessage` (schema-less protobuf), `AppleLZ4`
  (`bv41`/`bv4-`/`bv4$`, the block by COMPRESSION_LZ4_RAW), `TplImage` (Goodnotes' self-describing record), `EventIndex` (kinds), `NoteLog` (the per-page item
  records), `ItemDecoder` strategies in an `ItemDecoderRegistry` (`StrokeItemDecoder`, `LineItemDecoder`), `GoodnotesReader`, `DecodeReport`.
- `GoodnotesImport` (decoder + InkCore + InkLibrary): `GoodnotesConverter` (one `ContentConverter` strategy per kind: stroke, line, image), `NotebookWriter` (the
  app's own `NotebookStorage` + `DirectoryAssetStore`, read back and checked), `LibraryImporter` (prepare off the main thread, adopt into the library),
  `BatchImporter` (several files, one after another), `DeterministicID` (v5 ids, see below), `UnknownRecordsSidecar`.
- `GoodnotesFixtures`: builds small synthetic `.goodnotes` zips for the tests (no owner content in the repository).
- App: the library's import button (`.fileImporter`) and Files "open in" (`.goodnotes` document type), `GoodnotesImportModel` (the model), `GoodnotesImportPresenter`
  (progress and result). Launch flags: `-RAVENINK_IMPORT_GOODNOTES "a|b|c"` (stands in for the picker), `-RAVENINK_IMPORT_DELAY s`, `-RAVENINK_OPEN title`,
  `-RAVENINK_PAGE n`, `-RAVENINK_CAMERA "x,y,zoom"`.
- Same notebook every time: the notebook id is a name-based UUID (v5) of the Goodnotes document id, a page's of the Goodnotes page id, a picture's of its page and place,
  and the files are byte-identical on every conversion. Importing a document the library already has (earlier import, or synced down from another device or from a later
  server backfill) opens the existing notebook instead of making a second one (`NotebookLibrary.adopt(id:)`). A notebook deleted here that the server has not heard of yet
  is refused until the next sync.
- No collision with PR 9's ravenh import (`InkImport`, `HnoteImporter.notebookID`): a ravenh notebook keeps its server id, a UUID the server made with `gen_random_uuid()` (version 4),
  where a Goodnotes notebook's is version 5 of SHA-1(namespace + document id). Only an hnote id that is not a UUID is hashed (SHA-256, version bits set to 5): a 2^-122 chance of equalling a
  Goodnotes id, and the library refuses an equal id as already imported instead of overwriting (`NotebookLibrary.Failure.exists`).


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
  pen's default width is of the same size as before; `ConversionOptions.scaling = .keepUnits` keeps Goodnotes' numbers.
- Strokes -> strokes (colour to the exact byte, alpha kept), lines -> round-capped strokes, z-order kept, tombstones and empty items dropped, pages in the
  Goodnotes trash left out (`ConversionOptions.includeRemovedPages` keeps them), pictures -> picture items (centre, width, turn, crop; the file in the assets).
- Not in the owner's file, so unproven: pictures, text boxes, other shapes, stickers, links, audio. The decoder reports any item it has no decoder for as an
  unparsed record type (left out and listed in the result) rather than dropping it silently; the converter's picture path is tested on synthetic models only. Ravenink draws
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


## Pictures, and records that are not understood (owner's cs348 file, "could not import record 99 is not an item")
"Record 99" is the INDEX of a record in a note file, not a kind number: the second record of pair 49 has no item message (field 7). In the owner's cs348 notebook there are 3
of them (record 99 of one note, records 2373 and 3737 of the other) and each is a **picture** (a pasted screenshot): the second record holds the picture in field 1:
`{1 id, 2 frame {1 top-left (x, y), 2 size (w, h)}, 3 frame {1 centre, 2 size} (the same rectangle), 4 attachment id (a JPEG in attachments/), 5 {1 {1 z place, 2 second}}, 6 = 1,
15 clock, 18 = 24}`, and the descriptor carries the attachment id in its field 4. Verified: the frame matches the pasted screenshot in his JPG export of the page, the
size's proportion matches the JPEG's pixels. `PictureDecoder` reads it (any other field, frames that disagree, field 6 != 1 or a missing file leaves the picture out
instead of drawing it wrong). Pictures keep their z place; ravenink draws pictures under the ink (its fixed layer order).
- **Nothing fails a notebook any more.** A record that is not understood (an item of an unknown class, a pair whose second record is another kind of object, a record that is
  not a protobuf message, a stray descriptor, an event record of an unknown kind, a page without its note / paper / attachment) is left out with its bytes. The page imports
  with what was read (a page with no note comes in empty, with no paper on plain paper) and the result says exactly what was left out ("Not imported (ravenink cannot read these
  yet): page 1: ...").
- **Sidecar.** The app keeps each file's left-out records (raw bytes in base64 and a readable protobuf tree) in Documents/goodnotes-unknown-records/ (never inside the package, so
  never uploaded), so they can be decoded later without the original file.

## Importing several files at once (owner 2026-12-14)
The library's Import button takes many `.goodnotes` files (`fileImporter` with `allowsMultipleSelection`), and Files / AirDrop "open in" of several (one `onOpenURL` call each, joined
into the running batch). `BatchImporter` (GoodnotesImport) runs the queue one file after another off the main thread: prepare (read, convert, write to a temp package), adopt into
the library (on the main thread), let go, next: one file in memory at a time. A failure, a record not understood or a duplicate in one file never stops the others. One progress
card ("3 of 12: name", Cancel; files added while it runs raise the total) and one result card at the end: a row per file (pages, strokes, pictures, "n records not imported" with the
per-page list, "already in library" by the deterministic id, or "failed: why"); a row of a finished notebook opens it. Cancel stops after the file in hand, keeps the finished,
and lists the rest as cancelled. Tests: `BatchImporterTests` (bad file in the middle, duplicates incl. the same document under another name, cancel, files added mid-run, one file in
memory at a time, a document deleted here) and `GoodnotesImportUITests` (iPad + iPhone: five fixture files with a duplicate, a broken file and an unreadable record; cancel; one file).
UI fixtures: `raveninkUITests/GoodnotesFixtures/` (written by `GOODNOTES_WRITE_UI_FIXTURES=1 swift test --filter testWriteTheUITestFixtures`). The launch flag
`-RAVENINK_IMPORT_GOODNOTES "a|b|c"` stands in for the picker; `-RAVENINK_IMPORT_DELAY s` slows each file so a test can watch and cancel.
## Review round 3 (opus, 2026-12-14)
- cs348 pictures checked against the owner's own Goodnotes page exports (2244 x 2904 = 2 x page units): each attachment drawn into its decoded frame matches
  the export at offset 0 (best of a +-6 unit search; mean grey difference 0.8-1.1 of 255). No turn, no crop; frame aspect = JPEG aspect within 0.1 %.
- No stroke lies under a picture in that file (every stroke in a picture's frame has a higher z), so ravenink's pictures-under-ink order matches. Any future
  file where one does gets a page note ("N strokes were under a picture in Goodnotes ...").
- Multi-import (review): ten 40 MB files in one batch leave the footprint flat between files (165 -> 86 MB, no growth): one file in memory at a time.
  Files cancelled before they were read are handed to `discard` (the app removes their Files Inbox copies); each result row also shows pages left out from
  the Goodnotes trash and the converter's page notes (the one-file alert showed them, the batch rows had dropped them).
