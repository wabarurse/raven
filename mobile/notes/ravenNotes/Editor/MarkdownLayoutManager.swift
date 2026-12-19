import UIKit

/// Draws what Markdown shows that is not a glyph: the panel behind a fenced
/// code block, the bar beside a quote, a thematic break's line, a task's
/// checkbox and a list item's dot. The text itself is untouched; these are
/// painted where the styler's `.raven…` attributes say (TextKit 1).
final class MarkdownLayoutManager: NSLayoutManager {
  var theme = EditorTheme()

  override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
    drawBlocks(glyphsToShow, origin)
    super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    drawMarks(glyphsToShow, origin)
    drawImages(glyphsToShow, origin)
  }

  /// An embedded picture, in the line the styler made tall enough for it.
  private func drawImages(_ glyphs: NSRange, _ origin: CGPoint) {
    guard let storage = textStorage, let context = UIGraphicsGetCurrentContext() else { return }
    let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    storage.enumerateAttribute(.ravenImage, in: characters, options: []) { value, range, _ in
      guard let embed = value as? EmbedImage, let rect = self.imageRect(forCharacterAt: range.location) else { return }
      let drawn = rect.offsetBy(dx: origin.x, dy: origin.y)
      context.saveGState()
      UIBezierPath(roundedRect: drawn, cornerRadius: 6).addClip()
      embed.image.draw(in: drawn)
      context.restoreGState()
    }
  }

  /// Where the picture of the embed at `location` is drawn (text container
  /// coordinates). Also what a tap is tested against.
  func imageRect(forCharacterAt location: Int) -> CGRect? {
    guard let storage = textStorage, location < storage.length,
          let embed = storage.attribute(.ravenImage, at: location, effectiveRange: nil) as? EmbedImage else { return nil }
    let line = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: location), effectiveRange: nil)
    return CGRect(x: line.minX + (textContainers.first?.lineFragmentPadding ?? 0), y: line.minY, width: embed.size.width, height: embed.size.height)
  }

  /// The rect a run of whole lines covers, container-wide.
  private func lineRect(forCharacterRange range: NSRange, in container: NSTextContainer) -> CGRect {
    let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
    var rect = CGRect.null
    enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, _, _ in rect = rect.union(fragment) }
    return rect
  }

  /// The container the drawn glyphs are in: the editor has one, a PDF one per page.
  private func container(for glyphs: NSRange) -> NSTextContainer? {
    guard glyphs.length > 0, textContainers.count > 1 else { return textContainers.first }
    return textContainer(forGlyphAt: glyphs.location, effectiveRange: nil)
  }

  private func drawBlocks(_ glyphs: NSRange, _ origin: CGPoint) {
    guard let storage = textStorage, let container = container(for: glyphs), let context = UIGraphicsGetCurrentContext() else { return }
    let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    // On a page of a PDF a block is drawn as far as that page holds it.
    let page = textContainers.count > 1 ? characterRange(forGlyphRange: glyphRange(for: container), actualGlyphRange: nil) : nil
    storage.enumerateAttribute(.ravenBlock, in: characters, options: []) { value, range, _ in
      guard let raw = value as? String, let block = MarkdownBlock(rawValue: raw) else { return }
      // The attribute run is cut at the drawn range: take the whole block so its corners are right.
      var whole = NSRange()
      _ = storage.attribute(.ravenBlock, at: range.location, longestEffectiveRange: &whole, in: NSRange(location: 0, length: storage.length))
      if let page { whole = NSIntersectionRange(whole, page) }
      var rect = self.lineRect(forCharacterRange: whole, in: container)
      guard !rect.isNull else { return }
      rect.origin.x = origin.x
      rect.origin.y += origin.y
      rect.size.width = container.size.width
      context.saveGState()
      switch block {
      case .code:
        context.setFillColor(self.theme.codeBackground.cgColor)
        context.addPath(UIBezierPath(roundedRect: rect.insetBy(dx: 0, dy: -3), cornerRadius: 6).cgPath)
        context.fillPath()
      case .quote:
        context.setFillColor(self.theme.muted.withAlphaComponent(0.6).cgColor)
        context.fill(CGRect(x: rect.minX, y: rect.minY, width: 2, height: rect.height))
      case .rule:
        context.setFillColor(self.theme.rule.cgColor)
        // One line per rule line, through its middle.
        self.enumerateLineFragments(forGlyphRange: self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { fragment, used, _, _, _ in
          let y = origin.y + fragment.minY + min(used.height, fragment.height) / 2
          context.fill(CGRect(x: rect.minX, y: y, width: rect.width, height: 1))
        }
      }
      context.restoreGState()
    }
  }

  private func drawMarks(_ glyphs: NSRange, _ origin: CGPoint) {
    guard let storage = textStorage, let container = container(for: glyphs), let context = UIGraphicsGetCurrentContext() else { return }
    let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    storage.enumerateAttribute(.ravenCheckbox, in: characters, options: []) { value, range, _ in
      guard let checked = (value as? NSNumber)?.boolValue else { return }
      guard let box = self.checkboxRect(forCharacterAt: range.location, in: container) else { return }
      let rect = box.offsetBy(dx: origin.x, dy: origin.y)
      context.saveGState()
      let path = UIBezierPath(roundedRect: rect, cornerRadius: 3.5)
      if checked {
        context.setFillColor(self.theme.checkbox.cgColor)
        context.addPath(path.cgPath)
        context.fillPath()
        context.setStrokeColor(self.theme.checkboxTick.cgColor)
        context.setLineWidth(1.8)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.move(to: CGPoint(x: rect.minX + rect.width * 0.24, y: rect.minY + rect.height * 0.53))
        context.addLine(to: CGPoint(x: rect.minX + rect.width * 0.43, y: rect.minY + rect.height * 0.71))
        context.addLine(to: CGPoint(x: rect.minX + rect.width * 0.77, y: rect.minY + rect.height * 0.31))
        context.strokePath()
      } else {
        context.setStrokeColor(self.theme.muted.cgColor)
        context.setLineWidth(1.5)
        context.addPath(UIBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 3).cgPath)
        context.strokePath()
      }
      context.restoreGState()
    }
    storage.enumerateAttribute(.ravenBullet, in: characters, options: []) { value, range, _ in
      guard value != nil else { return }
      let glyph = self.glyphRange(forCharacterRange: NSRange(location: range.location, length: 1), actualCharacterRange: nil)
      let bounds = self.boundingRect(forGlyphRange: glyph, in: container)
      let size: CGFloat = 5
      let line = self.lineFragmentUsedRect(forGlyphAt: glyph.location, effectiveRange: nil)
      let height = min(bounds.height, self.theme.body.lineHeight)
      let dot = CGRect(x: origin.x + bounds.midX - size / 2, y: origin.y + line.minY + (height - size) / 2 + 1, width: size, height: size)
      context.setFillColor(self.theme.muted.cgColor)
      context.fillEllipse(in: dot)
    }
  }

  /// Where the 15pt checkbox for the task box starting at `location` is drawn
  /// (text container coordinates). Also what a tap is tested against.
  func checkboxRect(forCharacterAt location: Int, in container: NSTextContainer) -> CGRect? {
    guard let storage = textStorage, location < storage.length else { return nil }
    let glyph = glyphRange(forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
    guard glyph.length > 0 else { return nil }
    let bounds = boundingRect(forGlyphRange: glyph, in: container)
    let line = lineFragmentUsedRect(forGlyphAt: glyph.location, effectiveRange: nil)
    let size: CGFloat = 15
    let height = min(line.height, theme.body.lineHeight)
    return CGRect(x: bounds.minX + 1, y: line.minY + (height - size) / 2, width: size, height: size)
  }
}
