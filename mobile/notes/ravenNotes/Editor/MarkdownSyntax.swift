import Foundation

/// What the editor needs to know about a note's Markdown to style it: which
/// characters are syntax marks, which are bold, a link, a task box, a line of
/// code. A small line-based scanner, not a CommonMark implementation: it
/// never changes the text, only describes it (ranges are UTF-16, the units
/// TextKit and the stored offsets use). Pure, so it is unit-tested without a view.
enum MarkKind: Equatable {
  /// Syntax characters (`**`, `## `, backticks, link brackets, a quote's `> `):
  /// hidden in reading view and away from the caret, dimmed on the caret's line.
  case marker
  /// The whole heading line, `#`s included.
  case heading(level: Int)
  case bold, italic, strike, highlight
  /// Inline code, between its backticks.
  case code
  /// A line inside a fenced block; `delimiter` for the fence lines themselves.
  case codeBlock(delimiter: Bool)
  /// The whole quoted line.
  case quote
  /// The bullet or number of a list item ("-", "12.").
  case listMarker(ordered: Bool)
  /// A task box, the three characters `[ ]` / `[x]`.
  case checkbox(checked: Bool)
  /// The text of a checked task.
  case done
  /// A thematic break (`---`), the whole line.
  case rule
  /// The visible text of `[label](url)` or a bare URL.
  case link(url: String)
  /// The visible text of `[[target]]` / `[[target|alias]]`.
  case wikiLink(target: String)
  /// An image or file embed `![label](url)`, the whole construct.
  case embed(url: String, label: String)
}

struct MarkSpan: Equatable {
  let range: NSRange
  let kind: MarkKind
}

/// One line as the styler sees it.
struct MarkLine {
  /// The line without its newline.
  let range: NSRange
  var spans: [MarkSpan] = []
  /// Leading characters a wrapped line hangs under (a list item's indent, marker and task box).
  var hangingPrefix = 0
}

enum MarkdownSyntax {
  /// The fence a line is inside ("```", "~~~~"), or nil.
  typealias Fence = String?

  private static let fenceRe = JSRegex.make("^ {0,3}(`{3,}|~{3,})")
  private static let headingRe = JSRegex.make("^(#{1,6})([ \\t]+|$)")
  private static let ruleRe = JSRegex.make("^ {0,3}([-*_])(?:[ \\t]*\\1){2,}[ \\t]*$")
  private static let quoteRe = JSRegex.make("^ {0,3}>[ \\t]?")
  private static let listRe = JSRegex.make("^([ \\t]*)([-*+]|[0-9]{1,9}[.)])([ \\t]+|$)")
  private static let taskRe = JSRegex.make("^\\[([ xX])\\](?=[ \\t]|$)")

  private static let escapeRe = JSRegex.make("\\\\[\\\\`*_{}\\[\\]()#+\\-.!~=|>]", "g")
  private static let codeRe = JSRegex.make("(`+)(?!`)(.+?)(?<!`)\\1(?!`)", "g")
  private static let wikiRe = JSRegex.make("(!?)\\[\\[([^\\]\\n]+)\\]\\]", "g")
  private static let linkRe = JSRegex.make("(!?)\\[([^\\]\\n]*)\\]\\(([^)\\n]*)\\)", "g")
  private static let urlRe = JSRegex.make("https?://[^\\s<>\\]\\)]+", "g")
  private static let boldRe = JSRegex.make("(\\*\\*|__)(?=\\S)(.+?)(?<=\\S)\\1", "g")
  private static let italicStarRe = JSRegex.make("(?<![*\\\\])\\*(?![*\\s])(.+?)(?<![*\\s])\\*(?!\\*)", "g")
  private static let italicUnderRe = JSRegex.make("(?<![\\w_\\\\])_(?![_\\s])(.+?)(?<![_\\s])_(?![\\w_])", "g")
  private static let strikeRe = JSRegex.make("~~(?=\\S)(.+?)(?<=\\S)~~", "g")
  private static let highlightRe = JSRegex.make("==(?=\\S)(.+?)(?<=\\S)==", "g")
  private static let titleRe = JSRegex.make("^(\\S*)(?:\\s+[\"'].*)?$")

  /// The fence state after the lines of `text` before `location` (a line start).
  static func fence(before location: Int, in text: NSString) -> Fence {
    var fence: Fence = nil
    var at = 0
    while at < location {
      let line = text.lineRange(for: NSRange(location: at, length: 0))
      fence = next(fence, line: text.substring(with: line) as NSString)
      at = NSMaxRange(line)
      if line.length == 0 { break }
    }
    return fence
  }

  /// The fence state after `line`.
  static func next(_ fence: Fence, line: NSString) -> Fence {
    guard let marker = fenceRe.first(line)?.group(1) else { return fence }
    guard let open = fence else { return marker }
    return marker.first == open.first && marker.count >= open.count ? nil : open
  }

  /// Describe every line that starts inside `range` (at least the line at its
  /// start), given the fence state there. Returns the lines and the fence state after them.
  static func parse(_ text: NSString, range: NSRange, fence start: Fence) -> (lines: [MarkLine], fence: Fence) {
    var lines: [MarkLine] = []
    var fence = start
    var at = range.location
    let end = NSMaxRange(range)
    repeat {
      let paragraph = text.lineRange(for: NSRange(location: at, length: 0))
      var contentEnd = NSMaxRange(paragraph)
      while contentEnd > paragraph.location, isNewline(text.character(at: contentEnd - 1)) { contentEnd -= 1 }
      let content = NSRange(location: paragraph.location, length: contentEnd - paragraph.location)
      let line = text.substring(with: content) as NSString
      let after = next(fence, line: line)
      if fence != nil || after != nil {
        lines.append(MarkLine(range: content, spans: [MarkSpan(range: content, kind: .codeBlock(delimiter: fence == nil || after == nil))]))
      } else {
        lines.append(parseLine(line, at: content.location))
      }
      fence = after
      at = NSMaxRange(paragraph)
    } while at < end && at < text.length
    return (lines, fence)
  }

  private static func isNewline(_ unit: unichar) -> Bool { unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029 }

  /// One line outside a fence. `origin` is the line's offset in the document.
  static func parseLine(_ line: NSString, at origin: Int) -> MarkLine {
    var result = MarkLine(range: NSRange(location: origin, length: line.length))
    func add(_ location: Int, _ length: Int, _ kind: MarkKind) {
      if length > 0 { result.spans.append(MarkSpan(range: NSRange(location: origin + location, length: length), kind: kind)) }
    }
    var inlineStart = 0

    if let heading = headingRe.first(line) {
      add(0, line.length, .heading(level: (heading.group(1) ?? "").count))
      add(0, heading.end, .marker)
      inlineStart = heading.end
    } else if ruleRe.test(line) {
      add(0, line.length, .rule)
      return result
    } else if let quote = quoteRe.first(line) {
      add(0, line.length, .quote)
      add(0, quote.end, .marker)
      inlineStart = quote.end
    } else if let list = listRe.first(line) {
      let indent = (list.group(1) ?? "" as String).utf16.count
      let marker = (list.group(2) ?? "").utf16.count
      let ordered = (list.group(2) ?? "").last.map { $0 == "." || $0 == ")" } ?? false
      add(indent, marker, .listMarker(ordered: ordered))
      inlineStart = list.end
      let rest = line.substring(from: inlineStart) as NSString
      if let task = taskRe.first(rest) {
        let checked = task.group(1) != " "
        add(inlineStart, 3, .checkbox(checked: checked))
        inlineStart += 3
        // The space after the box belongs to the prefix.
        if inlineStart < line.length, line.character(at: inlineStart) == 0x20 || line.character(at: inlineStart) == 0x09 { inlineStart += 1 }
        if checked { add(inlineStart, line.length - inlineStart, .done) }
      }
      result.hangingPrefix = inlineStart
    }

    inline(line, from: inlineStart, add: add)
    return result
  }

  /// Inline marks in `line` from `start`. Code spans and link targets are
  /// literal: they are blanked in a scratch copy (same offsets) before the
  /// emphasis passes run, so `**` inside code or a URL is never bold.
  private static func inline(_ line: NSString, from start: Int, add: (Int, Int, MarkKind) -> Void) {
    guard start < line.length else { return }
    var units = [unichar](repeating: 0x20, count: line.length)
    line.getCharacters(&units, range: NSRange(location: 0, length: line.length))
    for i in 0..<start { units[i] = 0x20 }
    func blank(_ range: NSRange) { for i in range.location..<NSMaxRange(range) { units[i] = 0x20 } }
    func scratch() -> NSString { NSString(characters: units, length: units.count) }

    // A backslash escape is two literal characters.
    for match in escapeRe.matches(scratch()) { blank(match.range) }

    for match in codeRe.matches(scratch()) {
      let ticks = match.result.range(at: 1).length
      add(match.index, ticks, .marker)
      add(match.index + ticks, match.range.length - 2 * ticks, .code)
      add(match.end - ticks, ticks, .marker)
      blank(match.range)
    }

    for match in wikiRe.matches(scratch()) {
      let bang = match.result.range(at: 1).length
      let inner = match.result.range(at: 2)
      let text = line.substring(with: inner) as NSString
      let pipe = JSString.indexOf(text, "|")
      let target = pipe < 0 ? text as String : text.substring(to: pipe)
      add(match.index, bang + 2, .marker)
      if pipe >= 0 {
        add(inner.location, pipe + 1, .marker)
        add(inner.location + pipe + 1, inner.length - pipe - 1, .wikiLink(target: target))
      } else {
        add(inner.location, inner.length, .wikiLink(target: target))
      }
      add(match.end - 2, 2, .marker)
      blank(match.range)
    }

    for match in linkRe.matches(scratch()) {
      let bang = match.result.range(at: 1).length
      let label = match.result.range(at: 2)
      let destination = match.result.range(at: 3)
      // `url "title"`: the URL is the first word.
      let url = titleRe.first(JSString.trim(line.substring(with: destination) as NSString))?.group(1) ?? line.substring(with: destination)
      if bang > 0 {
        add(match.index, match.range.length, .embed(url: url, label: line.substring(with: label)))
      } else {
        add(match.index, 1, .marker)
        add(label.location, label.length, .link(url: url))
        add(NSMaxRange(label), match.end - NSMaxRange(label), .marker)
      }
      // The label keeps its inline marks; the brackets and the target are literal.
      blank(NSRange(location: match.index, length: bang + 1))
      blank(NSRange(location: NSMaxRange(label), length: match.end - NSMaxRange(label)))
    }

    for match in urlRe.matches(scratch()) {
      // The full stop or comma that ends the sentence is not part of the address.
      var length = match.range.length
      while length > 0, let last = UnicodeScalar(line.character(at: match.index + length - 1)), ".,;:!?\"'".unicodeScalars.contains(last) { length -= 1 }
      add(match.index, length, .link(url: line.substring(with: NSRange(location: match.index, length: length))))
      blank(match.range)
    }

    func pairs(_ re: NSRegularExpression, _ width: Int, _ kind: MarkKind) {
      for match in re.matches(scratch()) {
        add(match.index, width, .marker)
        add(match.index + width, match.range.length - 2 * width, kind)
        add(match.end - width, width, .marker)
        // Blank the marks so `**` is not read again as two `*`.
        blank(NSRange(location: match.index, length: width))
        blank(NSRange(location: match.end - width, length: width))
      }
    }
    pairs(boldRe, 2, .bold)
    pairs(strikeRe, 2, .strike)
    pairs(highlightRe, 2, .highlight)
    pairs(italicStarRe, 1, .italic)
    pairs(italicUnderRe, 1, .italic)
  }
}
