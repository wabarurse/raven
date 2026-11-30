import PDFKit
import XCTest
@testable import ravenNotes

/// The editor's pure parts: what the Markdown scanner reports, the formatting
/// commands (ports of formattingCommands.ts and taskListShortcut.ts, with the
/// cases from their vitest files), the Return key in a list, and the save queue.
final class EditorTests: XCTestCase {
  // MARK: MarkdownSyntax

  /// "kind text" for every span of a single line, in source order.
  private func spans(_ line: String) -> [String] {
    let text = line as NSString
    return MarkdownSyntax.parseLine(text, at: 0).spans
      .sorted { $0.range.location != $1.range.location ? $0.range.location < $1.range.location : $0.range.length > $1.range.length }
      .map { "\(name($0.kind)) \(text.substring(with: $0.range))" }
  }

  private func name(_ kind: MarkKind) -> String {
    switch kind {
    case .marker: return "marker"
    case .heading(let level): return "h\(level)"
    case .bold: return "bold"
    case .italic: return "italic"
    case .strike: return "strike"
    case .highlight: return "highlight"
    case .code: return "code"
    case .codeBlock(let delimiter): return delimiter ? "fence" : "codeblock"
    case .quote: return "quote"
    case .listMarker(let ordered): return ordered ? "number" : "bullet"
    case .checkbox(let checked): return checked ? "checked" : "unchecked"
    case .done: return "done"
    case .rule: return "rule"
    case .link(let url): return "link(\(url))"
    case .wikiLink(let target): return "wiki(\(target))"
    case .embed(let url, _): return "embed(\(url))"
    }
  }

  func testInlineMarks() {
    XCTAssertEqual(spans("plain text"), [])
    XCTAssertEqual(spans("a **bold** b"), ["marker **", "bold bold", "marker **"])
    XCTAssertEqual(spans("*it* and _it_"), ["marker *", "italic it", "marker *", "marker _", "italic it", "marker _"])
    XCTAssertEqual(spans("~~gone~~ ==lit=="), ["marker ~~", "strike gone", "marker ~~", "marker ==", "highlight lit", "marker =="])
    XCTAssertEqual(spans("**bold *both* bold**"), ["marker **", "bold bold *both* bold", "marker *", "italic both", "marker *", "marker **"])
    XCTAssertEqual(spans("use `a*b*c` here"), ["marker `", "code a*b*c", "marker `"], "marks inside code are literal")
    XCTAssertEqual(spans("snake_case_name and 2 * 3 * 4"), [], "underscores inside words and spaced stars are not emphasis")
    XCTAssertEqual(spans("\\*not italic\\*"), [], "escaped marks are literal")
  }

  func testLinks() {
    XCTAssertEqual(spans("see [the docs](https://example.com/a_b) now"), ["marker [", "link(https://example.com/a_b) the docs", "marker ](https://example.com/a_b)"])
    XCTAssertEqual(spans("go to https://example.com/x_y."), ["link(https://example.com/x_y) https://example.com/x_y"], "the sentence's full stop is not part of the address")
    XCTAssertEqual(spans("[[Project Atlas]]"), ["marker [[", "wiki(Project Atlas) Project Atlas", "marker ]]"])
    XCTAssertEqual(spans("[[Plan#Goals|the goals]]"), ["marker [[", "marker Plan#Goals|", "wiki(Plan#Goals) the goals", "marker ]]"])
    XCTAssertEqual(spans("![shot](http://h/api/files/f1/content \"video\")"), ["embed(http://h/api/files/f1/content) ![shot](http://h/api/files/f1/content \"video\")"])
    XCTAssertEqual(spans("[**bold** label](x.md)"), ["marker [", "link(x.md) **bold** label", "marker **", "bold bold", "marker **", "marker ](x.md)"])
  }

  func testBlocks() {
    XCTAssertEqual(spans("## Title"), ["h2 ## Title", "marker ## "])
    XCTAssertEqual(spans("#tag is not a heading"), [])
    XCTAssertEqual(spans("###### six"), ["h6 ###### six", "marker ###### "])
    XCTAssertEqual(spans("> quoted *text*"), ["quote > quoted *text*", "marker > ", "marker *", "italic text", "marker *"])
    XCTAssertEqual(spans("---"), ["rule ---"])
    XCTAssertEqual(spans("* * *"), ["rule * * *"])
    XCTAssertEqual(spans("- item"), ["bullet -"])
    XCTAssertEqual(spans("  12. item"), ["number 12."])
    XCTAssertEqual(spans("- [ ] todo"), ["bullet -", "unchecked [ ]"])
    XCTAssertEqual(spans("- [x] done **it**"), ["bullet -", "checked [x]", "done done **it**", "marker **", "bold it", "marker **"])
    XCTAssertEqual(spans("[ ] no bullet"), [], "a task box only counts on a list item")
    XCTAssertEqual(spans("-5 degrees"), [], "a negative number is not a list")
    XCTAssertEqual(MarkdownSyntax.parseLine("    - [ ] nested" as NSString, at: 0).hangingPrefix, 10)
    XCTAssertEqual(MarkdownSyntax.parseLine("1. one" as NSString, at: 0).hangingPrefix, 3)
  }

  func testFencedCodeIsLiteralAndTracksItsFence() {
    let text = "intro **b**\n```swift\nlet a = **1**\n```\nafter *i*\n~~~~\n```\n~~~\n~~~~\nend" as NSString
    let parsed = MarkdownSyntax.parse(text, range: NSRange(location: 0, length: text.length), fence: nil)
    let kinds = parsed.lines.map { line in line.spans.map { name($0.kind) }.joined(separator: ",") }
    XCTAssertEqual(kinds, ["marker,bold,marker", "fence", "codeblock", "fence", "marker,italic,marker", "fence", "codeblock", "codeblock", "fence", ""])
    XCTAssertNil(parsed.fence)
    // Lines keep their document offsets.
    XCTAssertEqual(parsed.lines[4].spans.first { $0.kind == .italic }.map { text.substring(with: $0.range) }, "i")

    XCTAssertEqual(MarkdownSyntax.fence(before: 0, in: text), nil)
    XCTAssertEqual(MarkdownSyntax.fence(before: text.range(of: "let a").location, in: text), "```")
    XCTAssertEqual(MarkdownSyntax.fence(before: text.range(of: "after").location, in: text), nil)
    XCTAssertEqual(MarkdownSyntax.fence(before: text.range(of: "end").location, in: text), nil)
    // An unclosed fence runs to the end.
    let open = "a\n```\nb\nc" as NSString
    XCTAssertEqual(MarkdownSyntax.parse(open, range: NSRange(location: 0, length: open.length), fence: nil).fence, "```")
  }

  func testParsingARangeCoversTheLinesThatStartInIt() {
    let text = "one\ntwo\nthree\n" as NSString
    func lines(_ range: NSRange) -> [String] { MarkdownSyntax.parse(text, range: range, fence: nil).lines.map { text.substring(with: $0.range) } }
    XCTAssertEqual(lines(NSRange(location: 0, length: text.length)), ["one", "two", "three"])
    XCTAssertEqual(lines(NSRange(location: 4, length: 0)), ["two"])
    XCTAssertEqual(lines(NSRange(location: 5, length: 5)), ["two", "three"])
    XCTAssertEqual(lines(NSRange(location: text.length, length: 0)), [""])
  }

  // MARK: Styling (attributes only; the characters never change)

  @MainActor
  func testStylingNeverChangesTheTextAndHidesMarksAwayFromTheCaret() {
    let source = "# Title\n\nSome **bold** and [[Missing]] text.\n\n- [ ] task\n- item\n\n```\ncode **here**\n```\n> quote\n"
    let storage = NSTextStorage(string: source)
    var styler = MarkdownStyler()
    styler.linkExists = { $0 != "Missing" }
    styler.style(storage, range: NSRange(location: 0, length: storage.length), reveal: [])
    XCTAssertEqual(storage.string, source)

    let text = source as NSString
    func font(_ needle: String) -> UIFont? { storage.attribute(.font, at: text.range(of: needle).location, effectiveRange: nil) as? UIFont }
    func attribute(_ key: NSAttributedString.Key, _ needle: String) -> Any? { storage.attribute(key, at: text.range(of: needle).location, effectiveRange: nil) }

    XCTAssertEqual(font("Title")?.pointSize, 26)
    XCTAssertEqual(font("# ")?.pointSize, 0.01, "the heading mark takes no room away from the caret")
    XCTAssertTrue(font("bold")?.fontDescriptor.symbolicTraits.contains(.traitBold) ?? false)
    XCTAssertEqual(font("**")?.pointSize, 0.01)
    XCTAssertEqual(attribute(.ravenWiki, "Missing") as? String, "Missing")
    XCTAssertNotNil(attribute(.underlineStyle, "Missing"), "a link to a missing note is dashed")
    XCTAssertEqual((attribute(.ravenCheckbox, "[ ]") as? NSNumber)?.boolValue, false)
    XCTAssertEqual(attribute(.ravenBlock, "code **here**") as? String, "code")
    XCTAssertFalse(font("here")?.fontDescriptor.symbolicTraits.contains(.traitBold) ?? true, "nothing inside a fence is bold")
    XCTAssertEqual(attribute(.ravenBlock, "quote") as? String, "quote")
    XCTAssertNotNil(attribute(.ravenBullet, "- item"))

    // The caret's line shows its marks, in place and at full size.
    let line = text.lineRange(for: text.range(of: "bold"))
    styler.style(storage, range: line, reveal: [line])
    XCTAssertEqual(font("**")?.pointSize, 16)
    XCTAssertEqual(font("# ")?.pointSize, 0.01, "other lines stay as they were")
    XCTAssertEqual(storage.string, source)

    // Only the caret's line: the task below a revealed line keeps its box.
    let first = text.lineRange(for: text.range(of: "- [ ] task"))
    styler.style(storage, range: NSRange(location: first.location, length: text.length - first.location), reveal: [first])
    XCTAssertNil(attribute(.ravenCheckbox, "[ ]"), "the caret's line shows its source")
    XCTAssertNotNil(attribute(.ravenBullet, "- item"), "the next line is not revealed with it")
  }

  @MainActor
  func testOpeningAFenceRestylesTheLinesBelowIt() {
    let storage = NSTextStorage(string: "a\nplain **bold**\nlast\n")
    let styler = MarkdownStyler()
    styler.style(storage, range: NSRange(location: 0, length: storage.length), reveal: [])
    func block(_ needle: String) -> String? {
      storage.attribute(.ravenBlock, at: (storage.string as NSString).range(of: needle).location, effectiveRange: nil) as? String
    }
    XCTAssertNil(block("plain"))

    // Type a fence on the first line: everything below becomes code, without being asked for.
    storage.replaceCharacters(in: NSRange(location: 0, length: 1), with: "```")
    let restyled = styler.style(storage, range: NSRange(location: 0, length: 3), reveal: [])
    XCTAssertEqual(block("plain"), "code")
    XCTAssertEqual(block("last"), "code")
    XCTAssertEqual(NSMaxRange(restyled), storage.length)

    // Close it after the first code line: only the lines whose state changed are redone.
    storage.replaceCharacters(in: NSRange(location: (storage.string as NSString).range(of: "last").location, length: 0), with: "```\n")
    styler.style(storage, range: NSRange(location: (storage.string as NSString).range(of: "```\n", options: .backwards).location, length: 4), reveal: [])
    XCTAssertEqual(block("plain"), "code")
    XCTAssertNil(block("last"))
  }

  // MARK: Commands

  private func run(_ source: String, _ command: (NSString, NSRange) -> TextEdit?) -> String? {
    // `|` marks the caret; `[` … `]` a selection.
    var text = source
    var selection = NSRange(location: 0, length: 0)
    if let open = text.range(of: "‹"), let close = text.range(of: "›") {
      let from = text.distance(from: text.startIndex, to: open.lowerBound)
      let to = text.distance(from: text.startIndex, to: close.lowerBound) - 1
      text = text.replacingOccurrences(of: "‹", with: "").replacingOccurrences(of: "›", with: "")
      selection = NSRange(location: from, length: to - from)
    } else if let caret = text.range(of: "|") {
      selection = NSRange(location: text.distance(from: text.startIndex, to: caret.lowerBound), length: 0)
      text = text.replacingOccurrences(of: "|", with: "")
    }
    guard let edit = command(text as NSString, selection) else { return nil }
    let result = NSMutableString(string: edit.applied(to: text))
    if edit.selection.length > 0 {
      result.insert("›", at: NSMaxRange(edit.selection))
      result.insert("‹", at: edit.selection.location)
    } else {
      result.insert("|", at: edit.selection.location)
    }
    return result as String
  }

  func testBoldWrapsAndUnwraps() {
    func bold(_ source: String) -> String? { run(source) { EditorCommands.wrap($0, selection: $1, before: "**") } }
    XCTAssertEqual(bold("a ‹word› b"), "a **‹word›** b")
    XCTAssertEqual(bold("a **‹word›** b"), "a ‹word› b")
    XCTAssertEqual(bold("a | b"), "a **‹text›** b", "nothing selected: a placeholder, selected")
    XCTAssertEqual(bold("‹all›"), "**‹all›**")
    XCTAssertEqual(run("a ‹b›") { EditorCommands.wrap($0, selection: $1, before: "[", after: "](https://)") }, "a [‹b›](https://)")
  }

  func testHeadingPrefixesAndUnprefixesLines() {
    func heading(_ source: String) -> String? { run(source) { EditorCommands.prefixLines($0, selection: $1, prefix: "## ") } }
    XCTAssertEqual(heading("ti|tle"), "## ti|tle")
    XCTAssertEqual(heading("## ti|tle"), "ti|tle")
    XCTAssertEqual(heading("|"), "## |", "on an empty line the caret lands after the mark, ready to type")
    XCTAssertEqual(heading("a\n‹b\nc›\nd"), "a\n## ‹b\n## c›\nd")
    XCTAssertEqual(heading("## a‹\n## b›"), "a‹\nb›")
    XCTAssertEqual(heading("## a‹\nb›"), "## ## a‹\n## b›", "only when every line has it is it removed")
    XCTAssertEqual(heading("‹one\n›two"), "## ‹one\n›two", "a selection that ends at a line start does not include that line")
  }

  /// The cases of the former TypeScript engine's `taskListShortcut.test.ts`.
  func testChecklistTogglesLikeTheSharedCommand() {
    func task(_ source: String) -> String? { run(source) { EditorCommands.toggleTask($0, selection: $1) } }
    XCTAssertEqual(task("buy milk|"), "- [ ] buy milk|")
    XCTAssertEqual(task("|"), "- [ ] |")
    XCTAssertEqual(task("  indented|"), "  - [ ] indented|")
    XCTAssertEqual(task("- item|"), "- [ ] item|")
    XCTAssertEqual(task("1. item|"), "1. [ ] item|")
    XCTAssertEqual(task("- [ ] todo|"), "- [x] todo|")
    XCTAssertEqual(task("- [x] done|"), "- [ ] done|")
    XCTAssertEqual(task("- [X] done|"), "- [ ] done|")
    XCTAssertEqual(task("‹one\n- two\n- [ ] three›"), "- [ ] ‹one\n- [ ] two\n- [ ] three›", "lines without a box get one; existing tasks are left alone")
    XCTAssertEqual(task("‹- [ ] a\n- [x] b›"), "‹- [x] a\n- [x] b›", "all tasks, not all checked: check them all")
    XCTAssertEqual(task("‹- [x] a\n- [X] b›"), "‹- [ ] a\n- [ ] b›")
    XCTAssertEqual(task("[ ] not a task|"), "- [ ] [ ] not a task|", "a box without a bullet is plain text")
  }

  func testATappedBoxFlips() {
    let text = "- [ ] a\n- [x] b" as NSString
    XCTAssertEqual(EditorCommands.flipTask(text, bracket: 2)?.applied(to: text as String), "- [x] a\n- [x] b")
    XCTAssertEqual(EditorCommands.flipTask(text, bracket: 10)?.applied(to: text as String), "- [ ] a\n- [ ] b")
    XCTAssertNil(EditorCommands.flipTask(text, bracket: 0))
    XCTAssertNil(EditorCommands.flipTask(text, bracket: 14))
  }

  func testReturnContinuesAListAndEndsItOnAnEmptyItem() {
    func enter(_ source: String) -> String? { run(source) { EditorCommands.newline($0, selection: $1) } }
    XCTAssertEqual(enter("- one|"), "- one\n- |")
    XCTAssertEqual(enter("  * one|"), "  * one\n  * |")
    XCTAssertEqual(enter("9. nine|"), "9. nine\n10. |")
    XCTAssertEqual(enter("3) three|"), "3) three\n4) |")
    XCTAssertEqual(enter("- [x] done|"), "- [x] done\n- [ ] |", "a new task starts unchecked")
    XCTAssertEqual(enter("- one| two"), "- one\n- | two", "mid-item: the rest moves to the new item")
    XCTAssertEqual(enter("- |"), "|", "an empty item ends the list")
    XCTAssertEqual(enter("a\n- [ ] |\nb"), "a\n|\nb")
    XCTAssertEqual(enter("> quote|"), "> quote\n> |")
    XCTAssertEqual(enter("> |"), "|")
    XCTAssertNil(enter("plain|"), "an ordinary line gets an ordinary Return")
    XCTAssertNil(enter("|- one"), "before the mark Return is just Return")
    XCTAssertNil(enter("‹- one›"), "a selection is replaced as usual")
  }

  func testPositionsMapThroughAnEdit() {
    let edit = TextEdit(replacements: [.init(range: NSRange(location: 2, length: 0), text: "abc"), .init(range: NSRange(location: 5, length: 2), text: "")], selection: NSRange(location: 0, length: 0))
    XCTAssertEqual(edit.applied(to: "0123456789"), "01abc234789")
    XCTAssertEqual(edit.map(0), 0)
    XCTAssertEqual(edit.map(2), 5, "a position at an insertion lands after it")
    XCTAssertEqual(edit.map(4), 7)
    XCTAssertEqual(edit.map(6), 8, "inside a deleted stretch: where it was")
    XCTAssertEqual(edit.map(9), 10)
  }

  // MARK: Embeds

  /// An embed on a line of its own shows its picture once it is loaded: the
  /// source stays in the text and takes no room, the line is as tall as the
  /// picture. Without a picture (a PDF, not loaded yet) it reads as its label.
  @MainActor
  func testAnEmbedShowsItsPictureOrItsLabel() {
    let source = "before\n![harbour.png](http://h/api/files/1/content)\n![📄 paper.pdf](http://h/api/files/2/content \"open:x\")\nafter\n"
    let text = source as NSString
    let storage = NSTextStorage(string: source)
    var styler = MarkdownStyler()
    styler.embedWidth = 300
    let picture = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400)).image { _ in }
    styler.embedImage = { $0 == "http://h/api/files/1/content" ? picture : nil }
    styler.style(storage, range: NSRange(location: 0, length: storage.length), reveal: [])
    XCTAssertEqual(storage.string, source)

    func attribute(_ key: NSAttributedString.Key, _ needle: String) -> Any? { storage.attribute(key, at: text.range(of: needle).location, effectiveRange: nil) }
    let embed = attribute(.ravenImage, "![harbour") as? EmbedImage
    XCTAssertEqual(embed?.size, CGSize(width: 300, height: 200), "fitted to the text column")
    XCTAssertEqual(embed?.url, "http://h/api/files/1/content")
    XCTAssertEqual((attribute(.font, "harbour.png") as? UIFont)?.pointSize, 0.01, "the picture's source takes no room")
    XCTAssertEqual((attribute(.paragraphStyle, "![harbour") as? NSParagraphStyle)?.minimumLineHeight, 200)

    XCTAssertNil(attribute(.ravenImage, "![📄"))
    XCTAssertEqual((attribute(.font, "paper.pdf") as? UIFont)?.pointSize, 16, "no picture: the label shows")
    XCTAssertEqual((attribute(.font, "![📄") as? UIFont)?.pointSize, 0.01)
    XCTAssertEqual((attribute(.font, "](http://h/api/files/2") as? UIFont)?.pointSize, 0.01)
    XCTAssertEqual(attribute(.ravenLink, "paper.pdf") as? String, "http://h/api/files/2/content")

    // On the caret's line the embed is its source again.
    let line = text.lineRange(for: text.range(of: "harbour"))
    styler.style(storage, range: line, reveal: [line])
    XCTAssertNil(attribute(.ravenImage, "![harbour"))
    XCTAssertEqual((attribute(.font, "harbour.png") as? UIFont)?.pointSize, 16)
    XCTAssertEqual((attribute(.paragraphStyle, "![harbour") as? NSParagraphStyle)?.minimumLineHeight, 0)
  }

  // MARK: Export pdf

  /// The exported PDF holds the title and the note's words as real text,
  /// without the Markdown marks, and runs over as many pages as it needs.
  @MainActor
  func testExportPdfTypesetsTheNoteAsTextOnPages() throws {
    let short = NotePDF.render(title: "Trip plan", markdown: "Some **bold** words and a [link](https://example.com).\n\n- [ ] pack\n- [x] book\n\n```\nlet x = 1\n```\n")
    XCTAssertEqual(String(decoding: short.prefix(5), as: UTF8.self), "%PDF-")
    // RAVEN_SHOTS_DIR (through scripts/test.mjs): keep the PDF, to look at the page.
    if let shots = ProcessInfo.processInfo.environment["RAVEN_SHOTS_DIR"], !shots.isEmpty {
      try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true)
      try? short.write(to: URL(fileURLWithPath: shots).appendingPathComponent("export-sample.pdf"))
    }
    let document = try XCTUnwrap(PDFDocument(data: short))
    XCTAssertEqual(document.pageCount, 1)
    XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 595, height: 842))
    let text = try XCTUnwrap(document.string)
    for words in ["Trip plan", "Some bold words and a link.", "pack", "book", "let x = 1"] {
      XCTAssertTrue(text.contains(words), "the page says \(words.debugDescription): \(text.debugDescription)")
    }
    for mark in ["**", "# ", "]("] {
      XCTAssertFalse(text.contains(mark), "no Markdown mark \(mark.debugDescription) in the PDF's text: \(text.debugDescription)")
    }
    // Known and accepted: a task's `[ ]` and a code block's fence lines hold
    // the room their box and panel are drawn in, so they stay in the PDF as
    // text that is not visible but is copied along.
    XCTAssertTrue(text.contains("[ ] pack") && text.contains("```"), text.debugDescription)

    let long = NotePDF.render(title: "Long", markdown: String(repeating: "A paragraph of the long note.\n\n", count: 200) + "the last line")
    let pages = try XCTUnwrap(PDFDocument(data: long))
    XCTAssertGreaterThan(pages.pageCount, 3)
    XCTAssertTrue(pages.page(at: pages.pageCount - 1)?.string?.contains("the last line") ?? false, "nothing is cut off at the end")

    let url = try NotePDF.write(title: "a/b: c?", markdown: "x")
    XCTAssertEqual(url.lastPathComponent, "a b  c.pdf")
    XCTAssertNotNil(PDFDocument(url: url))
  }

  // MARK: A long note

  /// A long note opens and types without a hitch: styling all of it is one
  /// short pass, and a keystroke restyles its own line, not the note.
  @MainActor
  func testALongNoteStylesWithinBudget() {
    let block = "## Section\n\nSome **bold** text with a [[Link]] and `code`, then [a link](https://example.com).\n\n- [ ] a task\n- [x] done\n1. one\n\n```\nlet x = 1\n```\n> quoted\n\n"
    let source = String(repeating: block, count: 400)
    let storage = NSTextStorage(string: source)
    let styler = MarkdownStyler()
    let length = storage.length
    XCTAssertGreaterThan(length, 60_000)

    // The way the editor styles a note it opens: one editing group. (Outside
    // a group every attribute change is its own edit: measured 9x slower.)
    var started = CFAbsoluteTimeGetCurrent()
    storage.beginEditing()
    styler.style(storage, range: NSRange(location: 0, length: length), reveal: [])
    storage.endEditing()
    let full = CFAbsoluteTimeGetCurrent() - started
    XCTAssertEqual(storage.string, source)

    // One keystroke in the last paragraph.
    let text = source as NSString
    let line = text.lineRange(for: NSRange(location: text.range(of: "> quoted", options: .backwards).location, length: 0))
    started = CFAbsoluteTimeGetCurrent()
    for _ in 0..<20 { styler.style(storage, range: NSRange(location: line.location + 3, length: 1), reveal: [line]) }
    let keystroke = (CFAbsoluteTimeGetCurrent() - started) / 20
    print(String(format: "EDITOR PERF chars=%d full=%.1fms keystroke=%.2fms", length, full * 1000, keystroke * 1000))

    // Measured on the simulator (debug build, 2026-11-22): 143ms and 2.6ms.
    XCTAssertLessThan(full, 0.5, "styling a \(length)-character note took \(full)s")
    XCTAssertLessThan(keystroke, 0.008, "a keystroke at the end of a long note took \(keystroke)s to restyle")
  }

  // MARK: The save queue (noteDraft.svelte.ts)

  @MainActor
  func testTheDraftSavesOncePerPauseAndKeepsFailedText() async {
    var saved: [String] = []
    var fail = false
    let draft = NoteDraft(content: "start") { text in
      if fail { return false }
      saved.append(text)
      return true
    }
    var errors: [String?] = []
    draft.onError = { errors.append($0) }

    // A burst of typing is one save, after the pause.
    draft.change("a")
    draft.change("ab")
    draft.change("abc")
    XCTAssertEqual(saved, [])
    try? await Task.sleep(for: .milliseconds(1100))
    XCTAssertEqual(saved, ["abc"])
    XCTAssertFalse(draft.hasPending)

    // Leaving flushes at once; flushing twice saves once.
    draft.change("abcd")
    draft.flush()
    draft.flush()
    XCTAssertEqual(saved, ["abc", "abcd"])

    // A newer stored copy is taken only when nothing local is unsaved.
    XCTAssertEqual(draft.receive("from sync"), "from sync")
    XCTAssertNil(draft.receive("from sync"), "the same copy again is nothing new")
    draft.change("typing")
    XCTAssertNil(draft.receive("from sync again"), "unsaved text is never replaced")

    // A failed save keeps the text and says so; the retry goes through.
    fail = true
    draft.flush()
    XCTAssertTrue(draft.hasPending)
    XCTAssertEqual(errors.last ?? nil, "your changes could not be saved. retry before leaving.")
    fail = false
    draft.flush()
    XCTAssertEqual(saved.last, "typing")
    XCTAssertNil(errors.last ?? nil)
    XCTAssertFalse(draft.hasPending)
  }
}
