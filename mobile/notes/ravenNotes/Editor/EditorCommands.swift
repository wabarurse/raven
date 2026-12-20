import Foundation

/// A change to the note's text: replacements in the coordinates of the text
/// before the change (ascending, not overlapping), and the selection after it.
struct TextEdit: Equatable {
  struct Replacement: Equatable {
    let range: NSRange
    let text: String
  }
  var replacements: [Replacement]
  var selection: NSRange

  /// The text after the edit (what the editor ends up holding).
  func applied(to text: String) -> String {
    let result = NSMutableString(string: text)
    for replacement in replacements.reversed() { result.replaceCharacters(in: replacement.range, with: replacement.text) }
    return result as String
  }

  /// Where `position` ends up. A position exactly at an insertion lands after it.
  func map(_ position: Int) -> Int {
    var shift = 0
    for replacement in replacements {
      let length = (replacement.text as NSString).length
      if NSMaxRange(replacement.range) <= position {
        shift += length - replacement.range.length
      } else if replacement.range.location < position {
        // Inside a replaced stretch: its end.
        return replacement.range.location + shift + length
      } else {
        break
      }
    }
    return position + shift
  }
}

/// The formatting bar's commands and the Return key in a list, as pure
/// functions on (text, selection). Ports of the former TypeScript notes engine's
/// `formattingCommands.ts` (`wrapSelection`, `prefixLines`) and
/// `taskListShortcut.ts` (`toggleTaskListItem`); the editor applies the
/// result through the text view so undo covers it.
enum EditorCommands {
  // MARK: bold, italic, code… (`wrapSelection`)

  /// Wrap the selection in `before` / `after`, or unwrap it when it already
  /// is. With nothing selected, the word "text" is inserted and selected.
  static func wrap(_ text: NSString, selection: NSRange, before: String, after: String? = nil, isMarker: (() -> Bool)? = nil) -> TextEdit {
    let after = after ?? before
    let beforeLength = (before as NSString).length, afterLength = (after as NSString).length
    let from = selection.location, to = NSMaxRange(selection)
    let wrapped = isMarker?() ?? (from >= beforeLength && to + afterLength <= text.length
      && text.substring(with: NSRange(location: from - beforeLength, length: beforeLength)) == before
      && text.substring(with: NSRange(location: to, length: afterLength)) == after)
    if wrapped {
      return TextEdit(replacements: [
        .init(range: NSRange(location: from - beforeLength, length: beforeLength), text: ""),
        .init(range: NSRange(location: to, length: afterLength), text: ""),
      ], selection: NSRange(location: from - beforeLength, length: selection.length))
    }
    let selected = selection.length > 0 ? text.substring(with: selection) : "text"
    return TextEdit(replacements: [.init(range: selection, text: before + selected + after)],
                    selection: NSRange(location: from + beforeLength, length: (selected as NSString).length))
  }


  // MARK: italic, bullet list, link (the format pill)

  /// Italic: `*` around the selection. A bold pair (`**`) is not italic, so a selection inside `**x**` is wrapped again
  /// (`***x***`) instead of the bold marks being taken for italic ones.
  static func italic(_ text: NSString, selection: NSRange) -> TextEdit {
    wrap(text, selection: selection, before: "*", after: "*", isMarker: { isItalicPair(text, selection: selection) })
  }

  /// Is the selection inside a single-star pair (and not inside a bold one)?
  static func isItalicPair(_ text: NSString, selection: NSRange) -> Bool {
    let from = selection.location, to = NSMaxRange(selection)
    guard from >= 1, to < text.length, text.character(at: from - 1) == 0x2A, text.character(at: to) == 0x2A else { return false }
    let starBefore = from >= 2 && text.character(at: from - 2) == 0x2A
    let starAfter = to + 1 < text.length && text.character(at: to + 1) == 0x2A
    // `**x**` is bold; `***x***` is bold and italic.
    if starBefore && starAfter {
      let thirdBefore = from >= 3 && text.character(at: from - 3) == 0x2A
      let thirdAfter = to + 2 < text.length && text.character(at: to + 2) == 0x2A
      return thirdBefore && thirdAfter
    }
    return !starBefore && !starAfter
  }

  /// A wiki link: `[[` `]]` around the selection (or a placeholder).
  static func wikiLink(_ text: NSString, selection: NSRange) -> TextEdit {
    wrap(text, selection: selection, before: "[[", after: "]]")
  }

  /// A bullet on every selected line, or off when all of them have one.
  static func bullet(_ text: NSString, selection: NSRange) -> TextEdit {
    prefixLines(text, selection: selection, prefix: "- ")
  }

  // MARK: what the format pill shows as on

  /// Which formats the caret (or the selection) is in.
  struct FormatState: Equatable {
    var heading = false, bold = false, italic = false, list = false, task = false, link = false
  }

  static func state(_ text: NSString, selection: NSRange) -> FormatState {
    guard selection.location != NSNotFound, selection.location <= text.length else { return FormatState() }
    let lines = selectedLines(text, selection)
    guard let first = lines.first else { return FormatState() }
    let line = text.substring(with: first)
    var result = FormatState()
    result.heading = line.range(of: "^#{1,6} ", options: .regularExpression) != nil
    result.task = line.range(of: "^\\s*- \\[[ xX]\\] ", options: .regularExpression) != nil
    result.list = !result.task && line.range(of: "^\\s*[-*+] ", options: .regularExpression) != nil
    // Bold / italic / link look at the selection, or at the word the caret is in.
    var range = selection
    if selection.length == 0 || lines.count > 1 { range = word(text, at: selection.location, within: first) }
    guard range.length > 0 else { return result }
    result.bold = isPair(text, range, "**")
    result.italic = isItalicPair(text, selection: range)
    result.link = isPair(text, range, "[[", "]]")
    return result
  }

  private static func isPair(_ text: NSString, _ range: NSRange, _ before: String, _ after: String? = nil) -> Bool {
    let after = after ?? before
    let b = (before as NSString).length, a = (after as NSString).length
    let from = range.location, to = NSMaxRange(range)
    return from >= b && to + a <= text.length
      && text.substring(with: NSRange(location: from - b, length: b)) == before
      && text.substring(with: NSRange(location: to, length: a)) == after
  }

  private static func word(_ text: NSString, at offset: Int, within line: NSRange) -> NSRange {
    func inWord(_ c: unichar) -> Bool { CharacterSet.alphanumerics.contains(Unicode.Scalar(c) ?? " ") || c == 0x27 || c == 0x2D || c == 0x5F }
    var start = offset, end = offset
    while start > line.location, inWord(text.character(at: start - 1)) { start -= 1 }
    while end < NSMaxRange(line), inWord(text.character(at: end)) { end += 1 }
    return NSRange(location: start, length: end - start)
  }

  // MARK: heading, quote, bullet (`prefixLines`)

  /// The lines the selection touches. A selection that ends exactly at a line start does not include that line.
  static func selectedLines(_ text: NSString, _ selection: NSRange) -> [NSRange] {
    let from = selection.location
    let last = selection.length > 0 ? NSMaxRange(selection) - 1 : from
    var lines: [NSRange] = []
    var at = text.lineRange(for: NSRange(location: from, length: 0)).location
    repeat {
      let line = text.lineRange(for: NSRange(location: at, length: 0))
      var end = NSMaxRange(line)
      while end > line.location, text.character(at: end - 1) == 0x0A || text.character(at: end - 1) == 0x0D { end -= 1 }
      lines.append(NSRange(location: line.location, length: end - line.location))
      if NSMaxRange(line) <= at { break }
      at = NSMaxRange(line)
    } while at <= last && at < text.length
    return lines
  }

  /// Put `prefix` in front of every selected line, or take it off when all of them have it.
  static func prefixLines(_ text: NSString, selection: NSRange, prefix: String) -> TextEdit {
    let lines = selectedLines(text, selection)
    let length = (prefix as NSString).length
    let remove = lines.allSatisfy { text.substring(with: $0).hasPrefix(prefix) }
    let edit = TextEdit(replacements: lines.map { .init(range: NSRange(location: $0.location, length: remove ? length : 0), text: remove ? "" : prefix) }, selection: selection)
    return TextEdit(replacements: edit.replacements, selection: mapped(selection, by: edit))
  }

  private static func mapped(_ selection: NSRange, by edit: TextEdit) -> NSRange {
    let from = edit.map(selection.location), to = edit.map(NSMaxRange(selection))
    return NSRange(location: from, length: max(0, to - from))
  }

  // MARK: checklist (`toggleTaskListItem`)

  // indent, list prefix (bullet or ordered), optional task marker, rest.
  private static let lineRe = JSRegex.make("^(\\s*)(?:([-*+]|\\d+[.)])[ \\t]+)?(?:\\[([ xX])\\][ \\t]?)?(.*)$")

  private struct ParsedLine {
    let indent: String
    let bullet: String?
    let task: String?
    let rest: String
  }

  private static func parse(_ line: NSString) -> ParsedLine {
    guard let m = lineRe.first(line) else { return ParsedLine(indent: "", bullet: nil, task: nil, rest: line as String) }
    let bullet = m.group(2), box = m.group(3), tail = m.group(4) ?? ""
    // A task marker only counts on a list item (`[ ] foo` without a bullet is plain text).
    let rest = bullet != nil || box == nil ? tail : "[\(box ?? " ")] \(tail)"
    return ParsedLine(indent: m.group(1) ?? "", bullet: bullet, task: bullet != nil ? box : nil, rest: rest)
  }

  /// For every selected line: plain text → `- [ ] text`, `- item` → `- [ ] item`,
  /// `- [ ] item` ⇄ `- [x] item`. With several lines, lines without a marker get
  /// one; only when every line already is a task do they flip (all checked →
  /// all unchecked, otherwise → all checked). Nil when there is nothing to change.
  static func toggleTask(_ text: NSString, selection: NSRange) -> TextEdit? {
    let lines = selectedLines(text, selection)
    let parsed = lines.map { parse(text.substring(with: $0) as NSString) }
    let allTasks = parsed.allSatisfy { $0.task != nil }
    let allChecked = allTasks && parsed.allSatisfy { $0.task?.lowercased() == "x" }
    var replacements: [TextEdit.Replacement] = []
    for (line, p) in zip(lines, parsed) {
      let content = text.substring(with: line) as NSString
      if p.task != nil {
        if !allTasks { continue } // adding markers elsewhere; leave existing tasks alone
        let bracket = JSString.indexOf(content, "[", from: (p.indent as NSString).length + ((p.bullet ?? "") as NSString).length)
        replacements.append(.init(range: NSRange(location: line.location + bracket + 1, length: 1), text: allChecked ? " " : "x"))
      } else if p.bullet != nil {
        // Right after the bullet's trailing white space.
        replacements.append(.init(range: NSRange(location: line.location + line.length - (p.rest as NSString).length, length: 0), text: "[ ] "))
      } else {
        replacements.append(.init(range: NSRange(location: line.location + (p.indent as NSString).length, length: 0), text: "- [ ] "))
      }
    }
    if replacements.isEmpty { return nil }
    let edit = TextEdit(replacements: replacements, selection: selection)
    return TextEdit(replacements: replacements, selection: mapped(selection, by: edit))
  }

  /// Flip the task box whose `[` is at `bracket` (a tap on a drawn checkbox).
  static func flipTask(_ text: NSString, bracket: Int) -> TextEdit? {
    guard bracket + 2 < text.length, text.character(at: bracket) == 0x5B, text.character(at: bracket + 2) == 0x5D else { return nil }
    let checked = text.character(at: bracket + 1) != 0x20
    return TextEdit(replacements: [.init(range: NSRange(location: bracket + 1, length: 1), text: checked ? " " : "x")], selection: NSRange(location: NSNotFound, length: 0))
  }

  // MARK: Return in a list or a quote

  private static let listItemRe = JSRegex.make("^([ \\t]*)(?:([-*+])|([0-9]{1,9})([.)]))([ \\t]+)(\\[[ xX]\\][ \\t]+)?")
  private static let quoteRe = JSRegex.make("^( {0,3}>[ \\t]?)")

  /// Return on a list item continues the list (`- `, the next number, a new
  /// unchecked box); on an empty item it ends the list instead. The same for
  /// a quote. Nil = an ordinary new line.
  static func newline(_ text: NSString, selection: NSRange) -> TextEdit? {
    guard selection.length == 0, let line = selectedLines(text, selection).first else { return nil }
    let content = text.substring(with: line) as NSString
    let caret = selection.location - line.location
    let prefix: Int
    let next: String
    if let item = listItemRe.first(content) {
      prefix = item.end
      let indent = item.group(1) ?? ""
      let marker = item.group(2) ?? "\((Int(item.group(3) ?? "") ?? 0) + 1)\(item.group(4) ?? ".")"
      next = indent + marker + (item.group(5) ?? " ") + (item.group(6) != nil ? "[ ] " : "")
    } else if let quote = quoteRe.first(content) {
      prefix = quote.end
      next = quote.string
    } else {
      return nil
    }
    // Inside the marker itself Return is just Return.
    if caret < prefix { return nil }
    if JSString.trim(content.substring(from: prefix) as NSString).length == 0 {
      // An empty item: Return ends the list.
      return TextEdit(replacements: [.init(range: line, text: "")], selection: NSRange(location: line.location, length: 0))
    }
    let inserted = "\n" + next
    return TextEdit(replacements: [.init(range: selection, text: inserted)], selection: NSRange(location: selection.location + (inserted as NSString).length, length: 0))
  }
}
