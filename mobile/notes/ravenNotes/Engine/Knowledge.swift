import Foundation

// The note index: port of the former TypeScript engine's `knowledge.ts`. What a note
// links to and how a link resolves, the rename rewrite, search and the
// excerpt a search row shows. Offsets are UTF-16 code units, as in the
// TypeScript. Checked against the frozen golden fixtures
// (golden/expected/knowledge.json, generated from the TypeScript) in
// ravenNotesTests/KnowledgeGoldenTests.

struct NoteDocument: Equatable {
  let id: String
  var title: String
  var content: String
}

struct NoteHeading: Equatable { let title: String; let level: Int; let from: Int; let to: Int }
struct NoteBlock: Equatable { let id: String; let from: Int; let to: Int }
struct NoteReference: Equatable {
  let from: Int
  let to: Int
  let target: String
  let alias: String?
  let embed: Bool
}

struct NoteMetadata: Equatable {
  var headings: [NoteHeading] = []
  var blocks: [NoteBlock] = []
  var tags: [String] = []
  var aliases: [String] = []
  var references: [NoteReference] = []
}

struct ResolvedReference: Equatable {
  let reference: NoteReference
  let sourceId: String
  let targetId: String?
  let destination: Int?
  let ambiguous: Bool
}

struct NoteIndex {
  let notes: [NoteDocument]
  let metadata: [String: NoteMetadata]
  var references: [ResolvedReference] = []
}

struct ResolvedTarget {
  let note: NoteDocument?
  let destination: Int?
  let ambiguous: Bool
  let section: String
}

struct NoteSearchResult: Equatable {
  let note: NoteDocument
  let offset: Int
  let excerpt: String
  let score: Int
}

enum Knowledge {
  // MARK: Helpers

  /// `text.trim().normalize('NFC').toLocaleLowerCase()`.
  static func normalize(_ text: String) -> String {
    (JSString.trim(text).precomposedStringWithCanonicalMapping as NSString).lowercased
  }

  private static let unquoteRe = JSRegex.make("^(['\"])(.*)\\1$")
  static func unquote(_ text: String) -> String {
    unquoteRe.replaceFirst(JSString.trim(text as NSString)) { $0.group(2) ?? "" } as String
  }

  /// Every UTF-16 unit but `\n` becomes a space, so offsets stay put.
  private static func blank(_ text: NSString) -> String {
    var units = [unichar](repeating: 0, count: text.length)
    text.getCharacters(&units, range: NSRange(location: 0, length: text.length))
    for i in units.indices where units[i] != 0x0A { units[i] = 0x20 }
    return String(utf16CodeUnits: units, count: units.count)
  }

  private static func blankMatches(_ text: NSString, _ re: NSRegularExpression) -> NSString {
    re.replaceAll(text) { blank($0.string as NSString) }
  }

  // MARK: Heading text

  private static let headingCode = JSRegex.make("`+([^`]+)`+", "g")
  private static let headingWiki = JSRegex.make("\\[\\[([^|\\]]+)(?:\\|([^\\]]+))?\\]\\]", "g")
  private static let headingLink = JSRegex.make("!?\\[([^\\]]*)\\]\\([^)]+\\)", "g")
  private static let headingPairs = JSRegex.make("(\\*\\*|__|~~|==)(.*?)\\1", "g")
  private static let headingEmphasis = JSRegex.make("(^|\\W)([*_])(?=\\S)(.+?)\\2(?=\\W|$)", "g")
  private static let headingEscapes = JSRegex.make("\\\\([\\\\`*{}[\\]()#+.!_>-])", "g")

  /// Heading references use the visible text, including words inside inline code.
  static func headingText(_ text: String) -> String {
    var s = text as NSString
    s = headingCode.replaceAll(s) { $0.group(1) ?? "" }
    s = headingWiki.replaceAll(s) { $0.group(2) ?? $0.group(1) ?? "" }
    s = headingLink.replaceAll(s) { $0.group(1) ?? "" }
    s = headingPairs.replaceAll(s) { $0.group(2) ?? "" }
    s = headingEmphasis.replaceAll(s) { ($0.group(1) ?? "") + ($0.group(3) ?? "") }
    s = headingEscapes.replaceAll(s) { $0.group(1) ?? "" }
    return JSString.trim(s) as String
  }

  // MARK: Prose mask

  private static let fenceMarker = JSRegex.make("^ {0,3}(`{3,}|~{3,})")
  private static let indentedCode = JSRegex.make("^( {4}|\\t)")
  private static let listItem = JSRegex.make("^\\s*[-*+] ")
  private static let inlineCode = JSRegex.make("(`+)([^`]|(?!\\1)`)*?\\1", "g")
  private static let comments = JSRegex.make("%%[\\s\\S]*?(?:%%|$)|<!--[\\s\\S]*?(?:-->|$)", "g")

  /// Mask literal regions (code, comments) without changing offsets. Every consumer shares these ranges.
  static func proseMask(_ content: String) -> String {
    let text = content as NSString
    var fence = ""
    var lines: [NSString] = []
    var at = 0
    // `content.split(/(?<=\n)/)`: lines that keep their newline.
    while at < text.length {
      let newline = text.range(of: "\n", options: [.literal], range: NSRange(location: at, length: text.length - at))
      let end = newline.location == NSNotFound ? text.length : newline.location + 1
      lines.append(text.substring(with: NSRange(location: at, length: end - at)) as NSString)
      at = end
    }
    let masked = NSMutableString()
    for line in lines {
      let marker = fenceMarker.first(line)?.group(1)
      if !fence.isEmpty {
        if let marker, marker.first == fence.first, marker.count >= fence.count { fence = "" }
        masked.append(blank(line))
      } else if let marker {
        fence = marker
        masked.append(blank(line))
      } else if indentedCode.test(line) && !listItem.test(line) {
        masked.append(blank(line))
      } else {
        masked.append(line as String)
      }
    }
    return blankMatches(blankMatches(masked, inlineCode), comments) as String
  }

  // MARK: Parse

  private static let frontmatterRe = JSRegex.make("^---\\r?\\n([\\s\\S]*?)\\r?\\n---(?:\\r?\\n|$)")
  private static let fieldRe = JSRegex.make("^(tags|aliases):\\s*(.*)$")
  private static let bracketsRe = JSRegex.make("^\\[|\\]$", "g")
  private static let listEntryRe = JSRegex.make("^\\s+-\\s+")
  private static let headingRe = JSRegex.make("^ {0,3}(#{1,6})[\\t ]+[^\\r\\n]*", "gm")
  private static let headingPrefix = JSRegex.make("^ {0,3}#{1,6}[\\t ]+")
  private static let headingSuffix = JSRegex.make("[\\t ]+#+[\\t ]*$")
  private static let blockRe = JSRegex.make("^.*\\s\\^([\\w-]+)\\s*$", "gm")
  private static let tagRe = JSRegex.make("(^|\\s)#([\\p{L}\\p{N}_/-]+)", "gu")
  private static let wikiRe = JSRegex.make("!?\\[\\[([^\\]\\n]+)\\]\\]", "g")
  private static let linkRe = JSRegex.make("(!?)\\[([^\\]\\n]+)\\]\\(([^\\s)]+)\\)", "g")
  private static let schemeRe = JSRegex.make("^[a-z][a-z\\d+.-]*:", "i")
  private static let mdTargetRe = JSRegex.make("\\.md(?:#|$)", "i")
  private static let mdSuffixRe = JSRegex.make("\\.md(?=#|$)", "i")
  private static let leadingHash = JSRegex.make("^#")

  /// An odd number of backslashes right before `at` escapes what follows.
  private static func escaped(_ content: NSString, _ at: Int) -> Bool {
    var count = 0
    var index = at - 1
    while index >= 0, content.character(at: index) == 0x5C { count += 1; index -= 1 }
    return count % 2 == 1
  }

  private static func unique(_ items: [String]) -> [String] {
    var seen = Set<String>()
    return items.filter { seen.insert($0).inserted }
  }

  static func parseNote(_ content: String) -> NoteMetadata {
    var metadata = NoteMetadata()
    let text = content as NSString
    var mask = proseMask(content) as NSString
    if let frontmatter = frontmatterRe.first(text) {
      var key = ""
      for line in JSString.split((frontmatter.group(1) ?? "") as NSString, "\n") {
        if let field = fieldRe.first(line) {
          key = field.group(1) ?? ""
          let value = bracketsRe.replaceAll((field.group(2) ?? "") as NSString) { _ in "" }
          if JSString.trim(value).length > 0 {
            let entries = JSString.split(value, ",").map { unquote($0 as String) }.filter { !$0.isEmpty }
            if key == "tags" { metadata.tags += entries } else { metadata.aliases += entries }
          }
        } else if !key.isEmpty, listEntryRe.test(line) {
          let entry = unquote(listEntryRe.replaceFirst(line) { _ in "" } as String)
          if key == "tags" { metadata.tags.append(entry) } else { metadata.aliases.append(entry) }
        } else if JSString.trim(line).length > 0 {
          key = ""
        }
      }
      mask = (blank(frontmatter.string as NSString) + mask.substring(from: frontmatter.range.length)) as NSString
    }
    for match in headingRe.matches(mask) {
      var raw = text.substring(with: match.range) as NSString
      raw = headingPrefix.replaceFirst(raw) { _ in "" }
      raw = headingSuffix.replaceFirst(raw) { _ in "" }
      let title = headingText(raw as String)
      if !title.isEmpty { metadata.headings.append(NoteHeading(title: title, level: (match.group(1) ?? "").count, from: match.index, to: match.end)) }
    }
    for match in blockRe.matches(mask) {
      var from = match.index
      while from > 0, text.character(at: from - 1) == 0x0A, from > 1, text.character(at: from - 2) != 0x0A {
        from = JSString.lastIndexOf(text, "\n", from - 2) + 1
      }
      metadata.blocks.append(NoteBlock(id: match.group(1) ?? "", from: from, to: match.end))
    }
    for match in tagRe.matches(mask) { metadata.tags.append(match.group(2) ?? "") }
    for match in wikiRe.matches(mask) {
      let from = match.index
      if escaped(text, from) { continue }
      let parts = JSString.split((match.group(1) ?? "") as NSString, "|").map { $0 as String }
      metadata.references.append(NoteReference(
        from: from, to: match.end, target: parts[0],
        alias: parts.count > 1 ? parts.dropFirst().joined(separator: "|") : nil,
        embed: match.string.hasPrefix("!")))
    }
    for match in linkRe.matches(mask) {
      let from = match.index
      if escaped(text, from) { continue }
      let href = match.group(3) ?? ""
      if schemeRe.test(href as NSString) || href.hasPrefix("//") { continue }
      if metadata.references.contains(where: { from >= $0.from && from < $0.to }) { continue }
      let target = JSString.decodeURIComponent(href) ?? href
      if !target.hasPrefix("#") && !mdTargetRe.test(target as NSString) { continue }
      metadata.references.append(NoteReference(
        from: from, to: match.end, target: mdSuffixRe.replaceFirst(target as NSString) { _ in "" } as String,
        alias: match.group(2), embed: !(match.group(1) ?? "").isEmpty))
    }
    // Stable, like Array.prototype.sort.
    metadata.references = metadata.references.enumerated().sorted { $0.element.from != $1.element.from ? $0.element.from < $1.element.from : $0.offset < $1.offset }.map(\.element)
    metadata.tags = unique(metadata.tags.map { leadingHash.replaceFirst($0 as NSString) { _ in "" } as String })
    metadata.aliases = unique(metadata.aliases)
    return metadata
  }

  // MARK: Index and resolution

  private static let mdEnd = JSRegex.make("\\.md$", "i")
  private static let typedRe = JSRegex.make("^note:(.+)$")

  static func resolveTarget(_ index: NoteIndex, sourceId: String, target: String) -> ResolvedTarget {
    let text = target as NSString
    let hash = JSString.indexOf(text, "#")
    let name = mdEnd.replaceFirst(hash < 0 ? text : JSString.slice(text, 0, hash)) { _ in "" } as String
    let section = hash < 0 ? "" : text.substring(from: hash + 1)
    let matches: [NoteDocument]
    if name.isEmpty {
      matches = index.notes.filter { $0.id == sourceId }
    } else if let typed = typedRe.first(name as NSString)?.group(1) {
      matches = index.notes.filter { $0.id == typed }
    } else {
      let wanted = normalize(name)
      matches = index.notes.filter { note in
        normalize(note.title) == wanted || (index.metadata[note.id]?.aliases.contains { normalize($0) == wanted } ?? false)
      }
    }
    let note = matches.count == 1 ? matches[0] : nil
    let metadata = note.flatMap { index.metadata[$0.id] }
    let destination: Int?
    if section.hasPrefix("^") {
      let id = String(section.dropFirst())
      destination = metadata?.blocks.first { $0.id == id }?.from
    } else if !section.isEmpty {
      let wanted = normalize(headingText(section))
      destination = metadata?.headings.first { normalize($0.title) == wanted }?.from
    } else {
      destination = 0
    }
    return ResolvedTarget(note: note, destination: destination, ambiguous: matches.count > 1, section: section)
  }

  static func buildIndex(_ notes: [NoteDocument]) -> NoteIndex {
    var metadata: [String: NoteMetadata] = [:]
    for note in notes { metadata[note.id] = parseNote(note.content) }
    var index = NoteIndex(notes: notes, metadata: metadata)
    for note in notes {
      for ref in metadata[note.id]?.references ?? [] {
        let resolved = resolveTarget(index, sourceId: note.id, target: ref.target)
        index.references.append(ResolvedReference(reference: ref, sourceId: note.id, targetId: resolved.note?.id, destination: resolved.destination, ambiguous: resolved.ambiguous))
      }
    }
    return index
  }

  // MARK: Rename

  private static let linkDestination = JSRegex.make("\\]\\([^)]+\\)")
  private static let firstHash = JSRegex.make("#")

  /// Rewrite the references that resolve to `targetId` for its new title.
  /// Only resolved references change; an explicit alias stays authored text.
  static func renameReferences(_ index: NoteIndex, targetId: String, title: String) -> [(id: String, content: String)] {
    var updates: [(id: String, content: String)] = []
    for note in index.notes {
      var content = note.content as NSString
      for resolved in index.references.filter({ $0.sourceId == note.id && $0.targetId == targetId }).reversed() {
        let ref = resolved.reference
        if ref.target.hasPrefix("note:") || ref.target.hasPrefix("#") { continue }
        let hash = JSString.indexOf(ref.target as NSString, "#")
        let target = title + (hash >= 0 ? (ref.target as NSString).substring(from: hash) : "")
        let original = JSString.slice(content, ref.from, ref.to)
        let replacement: NSString
        if JSString.indexOf(original, "[[") >= 0 {
          replacement = JSString.replaceFirst(original, ref.target, target)
        } else {
          let destination = "](" + JSString.encodeURI((firstHash.replaceFirst(target as NSString) { _ in ".md#" } as String) + (hash < 0 ? ".md" : "")) + ")"
          replacement = linkDestination.first(original).map { match in
            let before = original.substring(to: match.index), after = original.substring(from: match.end)
            return (before + JSString.expandReplacement(destination, matched: match.string, before: before, after: after) + after) as NSString
          } ?? original
        }
        content = (content.substring(to: ref.from) + (replacement as String) + content.substring(from: ref.to)) as NSString
      }
      if !content.isEqual(to: note.content) { updates.append((note.id, content as String)) }
    }
    return updates
  }

  // MARK: Search

  private static let queryTokens = JSRegex.make("(?:[^\\s\"]+|\"[^\"]*\")+", "g")
  private static let todoRe = JSRegex.make("- \\[ \\]")
  private static let doneRe = JSRegex.make("- \\[x\\]", "i")

  static func search(_ index: NoteIndex, _ query: String) -> [NoteSearchResult] {
    let tokens = queryTokens.matches(query as NSString).map(\.string)
    var results: [NoteSearchResult] = []
    notes: for note in index.notes {
      let metadata = index.metadata[note.id] ?? NoteMetadata()
      var offset = 0, score = 0
      for raw in tokens {
        let q = normalize(unquote(raw))
        if q.hasPrefix("tag:") {
          let wanted = leadingHash.replaceFirst(String(q.dropFirst(4)) as NSString) { _ in "" } as String
          if !metadata.tags.contains(where: { normalize($0) == wanted }) { continue notes }
          continue
        }
        if q.hasPrefix("path:") {
          if JSString.indexOf(normalize(note.title) as NSString, String(q.dropFirst(5))) < 0 { continue notes }
          continue
        }
        if q == "task:todo" || q == "task:done" {
          if !(q == "task:todo" ? todoRe : doneRe).test(note.content as NSString) { continue notes }
          continue
        }
        let title = normalize(note.title)
        let bodyOffset = JSString.indexOf((note.content as NSString).lowercased as NSString, q)
        let titleMatch = JSString.indexOf(title as NSString, q) >= 0 || metadata.aliases.contains { JSString.indexOf(normalize($0) as NSString, q) >= 0 }
        if !titleMatch && bodyOffset < 0 { continue notes }
        score += title == q ? 100 : titleMatch ? 30 : 10
        if bodyOffset >= 0 { offset = bodyOffset }
      }
      results.append(NoteSearchResult(note: note, offset: offset, excerpt: excerpt(note.content, offset), score: score))
    }
    return results.enumerated().sorted { a, b in
      if a.element.score != b.element.score { return a.element.score > b.element.score }
      let order = Collation.compare(a.element.note.title, b.element.note.title)
      return order == .orderedSame ? a.offset < b.offset : order == .orderedAscending
    }.map(\.element)
  }

  // MARK: Excerpts

  /// A readable one-liner around `offset`: markdown syntax and link ids
  /// stripped, the window centred on the match and cut on a word boundary.
  static func excerpt(_ content: String, _ offset: Int, length: Int = 150) -> String {
    let text = content as NSString
    let lineStart = max(0, JSString.lastIndexOf(text, "\n", max(0, offset - 1)) + 1)
    // Start at the line, unless the match is far into it: then a little before it.
    let from = offset - lineStart > 60 ? wordBoundary(text, offset - 40) : lineStart
    let stripped = stripMarkdown(JSString.slice(text, from, from + length * 3))
    let lead = from > lineStart ? "…" : ""
    if stripped.length <= length { return lead + (stripped as String) }
    let cut = JSString.lastIndexOf(stripped, " ", length)
    let kept = JSString.slice(stripped, 0, Double(cut) > Double(length) * 0.6 ? cut : length)
    return lead + (JSString.trimEnd(kept) as String) + "…"
  }

  /// Nearest space at or before `at`, so a snippet never starts mid-word.
  private static func wordBoundary(_ content: NSString, _ at: Int) -> Int {
    let space = JSString.lastIndexOf(content, " ", at)
    return space > at - 20 ? space + 1 : at
  }

  private static let stripFences = JSRegex.make("```[\\s\\S]*?(?:```|$)", "g")
  private static let stripTyped = JSRegex.make("!?\\[\\[[a-z]+:[^\\]|]+(?:\\|([^\\]]+))?\\]\\]", "gi")
  private static let stripWiki = JSRegex.make("!?\\[\\[([^\\]|]+)(?:\\|([^\\]]+))?\\]\\]", "g")
  private static let stripLinks = JSRegex.make("!?\\[([^\\]]*)\\]\\([^)]*\\)", "g")
  private static let stripTags = JSRegex.make("<[^>\\s][^>]*>", "g")
  private static let stripHeadings = JSRegex.make("^\\s{0,3}#{1,6}\\s+", "gm")
  private static let stripQuotes = JSRegex.make("^\\s{0,3}>\\s?", "gm")
  private static let stripBullets = JSRegex.make("^\\s*[-*+]\\s+(?:\\[[ xX]\\]\\s+)?", "gm")
  private static let stripMarks = JSRegex.make("[*_~`]", "g")
  private static let stripSpaces = JSRegex.make("\\s+", "g")

  /// Markdown → the words a human reads. Deliberately lossy: previews only.
  static func stripMarkdown(_ markdown: String) -> String { stripMarkdown(markdown as NSString) as String }

  static func stripMarkdown(_ markdown: NSString) -> NSString {
    var s = markdown
    s = stripFences.replaceAll(s) { _ in " " }
    s = stripTyped.replaceAll(s) { $0.group(1) ?? " " }
    s = stripWiki.replaceAll(s) { $0.group(2) ?? $0.group(1) ?? "" }
    s = stripLinks.replaceAll(s) { $0.group(1) ?? "" }
    s = stripTags.replaceAll(s) { _ in " " }
    s = stripHeadings.replaceAll(s) { _ in "" }
    s = stripQuotes.replaceAll(s) { _ in "" }
    s = stripBullets.replaceAll(s) { _ in "" }
    s = stripMarks.replaceAll(s) { _ in "" }
    s = stripSpaces.replaceAll(s) { _ in " " }
    return JSString.trim(s)
  }
}
