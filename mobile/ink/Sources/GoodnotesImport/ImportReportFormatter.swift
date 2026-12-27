import Foundation
import GoodnotesDecoder

/// The per-file report the tool prints: every page's counts, what was left out and why, and anything unparsed.
public enum ImportReportFormatter {
  public static func text(_ r: ImportResult) -> String {
    var out: [String] = []
    out.append("== \(r.source.lastPathComponent)")
    if let error = r.error { out.append("  FAILED: \(error)") }
    out.append("  title: \(r.title)")
    let d = r.decode
    for (i, p) in d.pages.enumerated() {
      let c = i < r.pages.count ? r.pages[i] : nil
      var line = String(format: "  page %d  strokes %d (nodes %d)  lines %d  images %d  erased items dropped %d", i + 1, p.strokes, p.strokeNodes, p.lines, p.images, p.tombstones)
      if p.shapes > 0 { line += "  shapes \(p.shapes)" }
      if p.emptyItems > 0 { line += "  empty items dropped \(p.emptyItems)" }
      out.append(line)
      if let c {
        out.append(String(format: "          paper: %@, Goodnotes %.0f x %.0f -> ravenink %.1f x %.1f (ink and paper scaled by %.4f)", c.background, c.goodnotesSize.x, c.goodnotesSize.y, c.size.x, c.size.y, c.scale))
        for n in c.notes { out.append("          note: \(n)") }
      }
      for g in d.leftOutGroups where g.page == i + 1 { out.append("          LEFT OUT: \(g.text) (\(g.bytes) bytes)") }
    }
    for p in d.removedPages {
      out.append("  page left out (in the document's trash): note \(p.noteID), strokes \(p.strokes), erased items \(p.tombstones)")
    }
    out.append("  skipped record types:")
    out.append("    erased items (tombstones): the eraser marks an item deleted and keeps it; not converted")
    for s in d.skippedKinds { out.append("    event kind \(s.kind) x\(s.count): \(s.reason)") }
    if !d.ignoredEntries.isEmpty { out.append("    other zip entries not read (\(d.ignoredEntries.count)): thumbnail, handwriting-search previews and indexes (derived data)") }
    for g in d.leftOutGroups where g.page == nil { out.append("  LEFT OUT (document): \(g.text)") }
    for p in d.pageProblems { out.append("  PAGE PROBLEM: \(p)") }
    if d.isClean { out.append("  unparsed record types: none") } else {
      out.append("  UNPARSED: \(d.allUnknown.count) record(s) left out of the notebook (everything else was imported):")
      for line in d.leftOutSentences { out.append("    \(line)") }
      if let sidecar = r.unknownSidecar { out.append("  their bytes are kept in \(sidecar.path) (not uploaded)") }
      out.append(r.strict ? "  --strict: this is a failure" : "  (not an error without --strict)")
    }
    if let package = r.package { out.append("  package: \(package.path)") }
    if let m = r.metadata { out.append("  notebook id (the same on every import of this document): \(m.notebookId)") }
    if let record = r.libraryRecord {
      out.append(r.libraryAddedNew ? "  library: adopted as notebook \(record.id.uuidString) (not synced: sync is the app's, and not run here)"
        : "  library: notebook \(record.id.uuidString) was already there from an earlier import: nothing added")
    }
    out.append(r.succeeded ? "  result: ok" : "  result: FAILED")
    return out.joined(separator: "\n")
  }

  /// The decoder's vocabulary: what a Goodnotes file can hold and what this importer does with each, printed by `--list-types`.
  public static let typeTable = """
    Goodnotes item types and what the importer does:
      variable-width stroke (class 1)  converted: a ravenink stroke (same quadratic centre line, radius per node), colour kept to the byte (both layouts the pen writes)
      path stroke (class 4)            converted: ravenink strokes, one per piece of the path (constant width or a radius per node)
      highlighter                      converted: ravenink strokes of the highlighter's width, colour and alpha kept
      straight line, polyline          converted: a ravenink stroke along the pieces (the pen's width as its diameter)
      rectangle, circle, ellipse       converted: a closed ravenink stroke along the outline
      picture (pasted image)           converted: a picture item at its frame, the file stored once by hash; a turn is kept; a stretched picture is stored at the
                                       frame's proportion. A picture whose frames disagree or that holds a field not understood is left out and reported
                                       (--strict makes it a failure). Ravenink draws pictures under the ink: a stroke Goodnotes had under one is reported
      PDF paper (attachment)           converted: a ravenink PDF page of the same file, the page of it the paper names
      text box                         left out and reported with its words (ravenink has no text boxes)
      erased item (tombstone)          dropped
      page in the document's trash     left out (--include-removed-pages keeps it)
      outline entries, view state, sync bookkeeping, handwriting-search index, thumbnail   not content: listed under "skipped record types", never counted as left out
    """
}
