import UIKit

extension NSAttributedString.Key {
  /// `MarkdownBlock` raw value on every character of a line that the layout manager decorates.
  static let ravenBlock = NSAttributedString.Key("raven.block")
  /// NSNumber(Bool): a task box (`[ ]`), drawn as a checkbox.
  static let ravenCheckbox = NSAttributedString.Key("raven.checkbox")
  /// A list bullet drawn as a dot in place of `-` / `*` / `+`.
  static let ravenBullet = NSAttributedString.Key("raven.bullet")
  /// The URL of a link.
  static let ravenLink = NSAttributedString.Key("raven.link")
  /// The target of a wiki link.
  static let ravenWiki = NSAttributedString.Key("raven.wiki")
  /// NSNumber(Bool) on the first character of every line: the line starts inside a fenced block.
  static let ravenFence = NSAttributedString.Key("raven.fence")
}

enum MarkdownBlock: String {
  case code, quote, rule
}

extension NSAttributedString.Key {
  /// `EmbedImage` on an embed whose picture is drawn in its line.
  static let ravenImage = NSAttributedString.Key("raven.image")
}

/// A picture embedded in a note, at the size it is drawn.
final class EmbedImage: NSObject {
  let url: String
  let image: UIImage
  let size: CGSize

  init(url: String, image: UIImage, size: CGSize) {
    self.url = url
    self.image = image
    self.size = size
  }
}

/// The editor's look: raven's editor theme (the former Svelte UI's `editorTheme.ts` +
/// `styles/notes.css`) as TextKit attributes. 16pt system text at a 1.6 line
/// rhythm on the editor ground, violet links, grey list marks, code on the
/// panel colour.
struct EditorTheme {
  var fontSize: CGFloat = 16
  /// CSS `line-height: 1.6`.
  var lineHeight: CGFloat = 1.6
  var text = Theme.UIKit.text
  var muted = Theme.UIKit.muted
  var accent = Theme.UIKit.accent
  var codeText = UIColor(hex: "#cccccc")
  /// Links and wiki links: white, underlined in grey (nothing is tinted).
  var linkUnderline = UIColor(hex: "#777777")
  var codeBackground = Theme.UIKit.panel
  var highlight = UIColor(white: 1, alpha: 0.2)
  var selection = UIColor(white: 1, alpha: 0.28)
  var rule = UIColor(hex: "#363636")
  /// A ticked task box: a white fill with a black tick.
  var checkbox = UIColor.white
  var checkboxTick = UIColor.black
  /// `--heading-N-size` (notes.css), then the editor's defaults for h4–h6.
  var headingScale: [CGFloat] = [1.625, 1.45, 1.25, 1.1, 1, 1]
  /// The width given to a task box (`.cm-task-checkbox` 15px + 5px margin).
  var checkboxWidth: CGFloat = 22
  /// The tallest an embedded picture is drawn in the text.
  var embedMaxHeight: CGFloat = 420

  /// The same look on paper: dark text on white ("export pdf").
  static var print: EditorTheme {
    var theme = EditorTheme()
    theme.fontSize = 12
    theme.text = UIColor(hex: "#1a1a1a")
    theme.muted = UIColor(hex: "#6b6b6b")
    theme.accent = UIColor(hex: "#1a1a1a")
    theme.linkUnderline = UIColor(hex: "#999999")
    theme.checkbox = UIColor(hex: "#1a1a1a")
    theme.checkboxTick = UIColor.white
    theme.codeText = UIColor(hex: "#222222")
    theme.codeBackground = UIColor(hex: "#f1f1f1")
    theme.rule = UIColor(hex: "#cfcfcf")
    theme.highlight = UIColor(red: 1, green: 0.9, blue: 0.4, alpha: 0.6)
    theme.embedMaxHeight = 360
    return theme
  }

  var body: UIFont { .systemFont(ofSize: fontSize) }
  var mono: UIFont { .monospacedSystemFont(ofSize: (fontSize * 0.9).rounded(), weight: .regular) }
  func heading(_ level: Int) -> UIFont { .systemFont(ofSize: (fontSize * headingScale[min(max(level, 1), 6) - 1]).rounded(), weight: .bold) }
  /// What a hidden syntax mark is set in: it keeps its place in the text and takes no room.
  var hidden: UIFont { .systemFont(ofSize: 0.01) }

  func paragraph(for font: UIFont, headIndent: CGFloat = 0, firstLineIndent: CGFloat = 0) -> NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    // The space a 1.6 line box adds beyond the font's own line.
    style.lineSpacing = max(0, font.pointSize * lineHeight - font.lineHeight)
    style.headIndent = headIndent
    style.firstLineHeadIndent = firstLineIndent
    return style
  }
}

/// Turns `MarkdownSyntax`'s description of the text into attributes. It only
/// ever sets attributes: the characters are the note's Markdown, unchanged.
struct MarkdownStyler {
  var theme = EditorTheme()
  /// Whether a wiki link's target exists (a missing one is drawn dimmed and dashed).
  var linkExists: (String) -> Bool = { _ in true }
  /// The picture an embed's URL shows, once it is loaded (nil: show the label).
  var embedImage: (String) -> UIImage? = { _ in nil }
  /// The width a picture may take: the text column.
  var embedWidth: CGFloat = 320

  var baseAttributes: [NSAttributedString.Key: Any] {
    [.font: theme.body, .foregroundColor: theme.text, .paragraphStyle: theme.paragraph(for: theme.body)]
  }

  /// Style every line that starts inside `range`, then keep going while the
  /// fenced-code state of the following lines differs from what they were
  /// last styled with (an opened or closed fence changes everything after it).
  /// Syntax marks on lines in `reveal` are shown dimmed; elsewhere they are
  /// hidden. Returns the range that was restyled.
  @discardableResult
  func style(_ storage: NSTextStorage, range requested: NSRange, reveal: [NSRange]) -> NSRange {
    let text = storage.string as NSString
    guard text.length > 0 else { return NSRange(location: 0, length: 0) }
    let start = text.lineRange(for: NSRange(location: min(requested.location, text.length), length: 0)).location
    let wantedEnd = min(NSMaxRange(requested), text.length)
    var fence = MarkdownSyntax.fence(before: start, in: text)
    var at = start
    while at < text.length {
      // Past the requested lines (a line that starts right at the end is one
      // of them: Return splits a line there), stop at the first line already
      // styled under this fence state.
      if at > wantedEnd {
        let recorded = (storage.attribute(.ravenFence, at: at, effectiveRange: nil) as? NSNumber)?.boolValue
        if recorded == (fence != nil) { break }
      }
      let parsed = MarkdownSyntax.parse(text, range: NSRange(location: at, length: 0), fence: fence)
      guard let line = parsed.lines.first else { break }
      apply(line, to: storage, text: text, startsInFence: fence, reveal: reveal)
      fence = parsed.fence
      let next = NSMaxRange(text.lineRange(for: NSRange(location: at, length: 0)))
      if next <= at { break }
      at = next
    }
    return NSRange(location: start, length: at - start)
  }

  private func revealed(_ line: NSRange, _ reveal: [NSRange]) -> Bool {
    // `reveal` holds whole lines, newline included: a line is revealed when it starts inside one.
    reveal.contains { $0.location <= line.location && line.location < max(NSMaxRange($0), $0.location + 1) }
  }

  private func apply(_ line: MarkLine, to storage: NSTextStorage, text: NSString, startsInFence: MarkdownSyntax.Fence, reveal: [NSRange]) {
    let paragraph = text.lineRange(for: NSRange(location: line.range.location, length: 0))
    guard paragraph.length > 0 else { return }
    let show = revealed(line.range, reveal)
    var attributes = baseAttributes
    attributes[.ravenFence] = NSNumber(value: startsInFence != nil)
    storage.setAttributes(attributes, range: paragraph)

    var lineFont = theme.body
    var firstLineIndent: CGFloat = 0
    var headIndent: CGFloat = 0
    var markers: [NSRange] = []
    var hideListMarker: NSRange?
    var embedHeight: CGFloat?

    // Blocks first (they set the line's font), then inline marks on top.
    for span in line.spans {
      switch span.kind {
      case .heading(let level):
        lineFont = theme.heading(level)
        storage.addAttribute(.font, value: lineFont, range: span.range)
      case .codeBlock(let delimiter):
        lineFont = theme.mono
        storage.addAttributes([.font: theme.mono, .foregroundColor: delimiter ? theme.muted : theme.codeText, .ravenBlock: MarkdownBlock.code.rawValue], range: paragraph)
        firstLineIndent = 12
        headIndent = 12
        if delimiter && !show {
          // Away from the caret the fence lines are only the panel's top and bottom padding.
          lineFont = .systemFont(ofSize: 5)
          storage.addAttributes([.font: lineFont, .foregroundColor: UIColor.clear], range: paragraph)
        }
      case .quote:
        storage.addAttributes([.ravenBlock: MarkdownBlock.quote.rawValue, .foregroundColor: theme.text.withAlphaComponent(0.82)], range: paragraph)
        firstLineIndent = 14
        headIndent = 14
      case .rule:
        storage.addAttributes([.ravenBlock: MarkdownBlock.rule.rawValue, .foregroundColor: show ? theme.muted : UIColor.clear], range: paragraph)
      default: break
      }
    }

    for span in line.spans {
      switch span.kind {
      case .marker: markers.append(span.range)
      case .bold: addTrait(.traitBold, storage, span.range)
      case .italic: addTrait(.traitItalic, storage, span.range)
      case .strike: storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: theme.text], range: span.range)
      case .highlight: storage.addAttribute(.backgroundColor, value: theme.highlight, range: span.range)
      case .code: storage.addAttributes([.font: theme.mono, .foregroundColor: theme.codeText, .backgroundColor: theme.codeBackground], range: span.range)
      case .listMarker(let ordered):
        storage.addAttribute(.foregroundColor, value: theme.muted, range: span.range)
        if !ordered {
          if show { continue }
          // Away from the caret an unordered item's mark is drawn as a dot.
          storage.addAttributes([.foregroundColor: UIColor.clear, .ravenBullet: true], range: span.range)
        }
        hideListMarker = span.range
      case .checkbox(let checked):
        storage.addAttribute(.font, value: theme.mono, range: span.range)
        if !show {
          // The box takes the three characters' place: give them its width.
          // (On the caret's line the task shows as its source, `[ ]` in grey, with no box.)
          let natural = (text.substring(with: span.range) as NSString).size(withAttributes: [.font: theme.mono]).width
          storage.addAttributes([.ravenCheckbox: NSNumber(value: checked), .foregroundColor: UIColor.clear, .kern: (theme.checkboxWidth - natural) / 3], range: span.range)
          // A task shows its box, not "- " and a box (`.cm-line:has(.cm-task-checkbox) .cm-list-bullet`).
          if let marker = hideListMarker, NSMaxRange(marker) < span.range.location {
            hide(NSRange(location: marker.location, length: span.range.location - marker.location), storage)
            storage.removeAttribute(.ravenBullet, range: marker)
          }
        } else {
          storage.addAttribute(.foregroundColor, value: theme.muted, range: span.range)
        }
      case .done:
        storage.addAttributes([.foregroundColor: theme.muted, .strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: theme.muted], range: span.range)
      case .link(let url):
        storage.addAttributes([.foregroundColor: theme.accent, .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: theme.linkUnderline, .ravenLink: url], range: span.range)
      case .wikiLink(let target):
        storage.addAttributes([.foregroundColor: theme.accent, .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: theme.linkUnderline, .ravenWiki: target], range: span.range)
        if !linkExists(target) {
          // `.note-link-missing`.
          storage.addAttributes([
            .foregroundColor: theme.accent.withAlphaComponent(0.65),
            .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDash.rawValue,
            .underlineColor: theme.accent.withAlphaComponent(0.65),
          ], range: span.range)
        }
      case .embed(let url, let label):
        storage.addAttributes([.foregroundColor: theme.accent, .ravenLink: url], range: span.range)
        // Away from the caret an embed is not its source: a loaded picture is
        // drawn in the line (the layout manager paints it; the characters stay
        // and take no room), anything else shows its label like a link.
        guard !show else { break }
        let labelRange = NSRange(location: span.range.location + 2, length: min((label as NSString).length, max(0, span.range.length - 2)))
        if let image = embedImage(url), image.size.width > 0, image.size.height > 0, span.range == line.range {
          let scale = min(1, embedWidth / image.size.width, theme.embedMaxHeight / image.size.height)
          let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
          hide(span.range, storage)
          storage.addAttribute(.ravenImage, value: EmbedImage(url: url, image: image, size: size), range: span.range)
          embedHeight = size.height
        } else {
          markers.append(NSRange(location: span.range.location, length: 2))
          markers.append(NSRange(location: NSMaxRange(labelRange), length: NSMaxRange(span.range) - NSMaxRange(labelRange)))
        }
      case .heading, .codeBlock, .quote, .rule: break
      }
    }

    for marker in markers {
      if show {
        storage.addAttribute(.foregroundColor, value: theme.muted, range: marker)
      } else {
        hide(marker, storage)
      }
    }

    // A wrapped list item hangs under its text, not under its mark.
    if line.hangingPrefix > 0 {
      let prefix = NSRange(location: line.range.location, length: min(line.hangingPrefix, line.range.length))
      headIndent = storage.attributedSubstring(from: prefix).size().width
    }
    var style = theme.paragraph(for: lineFont, headIndent: headIndent, firstLineIndent: firstLineIndent)
    if let embedHeight, let tall = style.mutableCopy() as? NSMutableParagraphStyle {
      // The line is as tall as its picture, with a little air under it.
      tall.minimumLineHeight = embedHeight
      tall.paragraphSpacing = 8
      style = tall
    }
    storage.addAttribute(.paragraphStyle, value: style, range: paragraph)
  }

  private func hide(_ range: NSRange, _ storage: NSTextStorage) {
    storage.addAttributes([.font: theme.hidden, .foregroundColor: UIColor.clear, .kern: 0], range: range)
    storage.removeAttribute(.backgroundColor, range: range)
  }

  /// Bold inside italic, italic inside a heading: add the trait to whatever font is already there.
  private func addTrait(_ trait: UIFontDescriptor.SymbolicTraits, _ storage: NSTextStorage, _ range: NSRange) {
    storage.enumerateAttribute(.font, in: range, options: []) { value, subrange, _ in
      guard let font = value as? UIFont, let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(trait)) else { return }
      storage.addAttribute(.font, value: UIFont(descriptor: descriptor, size: font.pointSize), range: subrange)
    }
  }
}
