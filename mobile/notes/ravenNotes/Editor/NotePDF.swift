import UIKit

/// "export pdf": the note as A4 pages, typeset the way reading view shows it
/// (the title, then the Markdown through the editor's own styler: marks
/// hidden, task boxes, bullets, code panels and loaded pictures drawn), dark
/// on white. The text in the PDF is real text: it can be selected and searched.
enum NotePDF {
  /// A4 at 72 points per inch.
  static let page = CGRect(x: 0, y: 0, width: 595, height: 842)
  static let margin: CGFloat = 56

  @MainActor
  static func render(title: String, markdown: String, images: [String: UIImage] = [:]) -> Data {
    let heading = title.replacingOccurrences(of: "\n", with: " ")
    let storage = NSTextStorage(string: "# \(heading)\n\n\(markdown)")
    var styler = MarkdownStyler()
    styler.theme = .print
    styler.embedImage = { images[$0] }
    let column = CGSize(width: page.width - 2 * margin, height: page.height - 2 * margin)
    styler.embedWidth = column.width
    let layout = MarkdownLayoutManager()
    layout.theme = styler.theme
    storage.addLayoutManager(layout)
    storage.beginEditing()
    styler.style(storage, range: NSRange(location: 0, length: storage.length), reveal: [])
    // On screen the syntax marks stay in the text and take no room; on paper
    // they are left out, so text copied or searched in the PDF has none.
    // (A picture's source stays: its line is where the picture is drawn.)
    var hidden: [NSRange] = []
    storage.enumerateAttribute(.font, in: NSRange(location: 0, length: storage.length), options: []) { value, range, _ in
      guard let font = value as? UIFont, font.pointSize < 1, storage.attribute(.ravenImage, at: range.location, effectiveRange: nil) == nil else { return }
      hidden.append(range)
    }
    for range in hidden.reversed() { storage.deleteCharacters(in: range) }
    storage.endEditing()

    // One container per page until every glyph has a place.
    var pages: [NSRange] = []
    while pages.count < 2000 {
      let container = NSTextContainer(size: column)
      container.lineFragmentPadding = 0
      layout.addTextContainer(container)
      let glyphs = layout.glyphRange(for: container)
      if glyphs.length == 0, !pages.isEmpty { break }
      pages.append(glyphs)
      if NSMaxRange(glyphs) >= layout.numberOfGlyphs { break }
    }

    let format = UIGraphicsPDFRendererFormat()
    format.documentInfo = [kCGPDFContextTitle as String: heading]
    return UIGraphicsPDFRenderer(bounds: page, format: format).pdfData { context in
      let origin = CGPoint(x: margin, y: margin)
      for glyphs in pages {
        context.beginPage()
        layout.drawBackground(forGlyphRange: glyphs, at: origin)
        layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
      }
    }
  }

  /// `sanitizeFileName` + ".pdf", written where the share sheet can read it.
  @MainActor
  static func write(title: String, markdown: String, images: [String: UIImage] = [:]) throws -> URL {
    let unsafe = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
    let name = title.components(separatedBy: unsafe).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent((name.isEmpty ? "note" : name) + ".pdf")
    try render(title: title, markdown: markdown, images: images).write(to: url, options: .atomic)
    return url
  }
}
