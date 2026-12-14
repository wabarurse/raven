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
      variable-width stroke (class 1)  converted: a ravenink stroke (same quadratic centre line, radius per node), colour kept to the byte
      straight line shape              converted: a ravenink stroke (round-capped line, width = the pen's)
      picture (pasted image)           converted: a picture item at its frame, the JPEG stored once by hash; a picture with a turn, a crop or a field not
                                       understood is left out, reported per page and kept in the sidecar (--strict makes it a failure). Ravenink draws
                                       pictures under the ink: a stroke Goodnotes had under one is reported
      PDF paper (attachment)           converted: a ravenink PDF page of the same file, one page per Goodnotes page
      erased item (tombstone)          dropped
      page in the document's trash     left out (--include-removed-pages keeps it)
      text box, other shapes, stickers, links, audio   not in the owner's math file; any such record is left out, reported and kept in the sidecar
      handwriting-search index, thumbnail, reading position   dropped (derived or not content)
    """
}
