import Foundation

/// How far apart and how thick a page's ruling is, relative to the page's width, so the ruling
/// zooms with the page and is never a screen-point constant. Port of ravenh's `PageGrid`.
public struct PageGrid: Equatable {
  /// Cells across the page width (fractional is fine: the last column is cut by the page edge).
  public var cellsAcross: Double
  /// Line width as a fraction of the page width.
  public var lineWidthFraction: Double

  /// The GoodNotes sample ravenh copies: 37.4 cells across, 2 px lines on a 1688 px wide page.
  public static let goodNotes = PageGrid(cellsAcross: 37.4, lineWidthFraction: 2.0 / 1688.0)

  public init(cellsAcross: Double, lineWidthFraction: Double = PageGrid.goodNotes.lineWidthFraction) {
    self.cellsAcross = max(cellsAcross, 1)
    self.lineWidthFraction = max(lineWidthFraction, 0)
  }

  /// Distance between lines, in the page's units, for a page `pageWidth` wide.
  public func pitch(pageWidth: Double) -> Double { max(pageWidth, 0.0001) / cellsAcross }

  /// Line width, in the page's units.
  public func lineWidth(pageWidth: Double) -> Double { pageWidth * lineWidthFraction }
}

/// The colours of the paper templates. `ravenh` is ravenh's `CanvasPalette.standard`:
/// white / #2b2b2b pages, ruling black at 16 % on light and white at 17 % on dark.
public struct PagePalette: Equatable {
  public var lightFill: RGBA
  public var darkFill: RGBA
  public var lightLine: RGBA
  public var darkLine: RGBA

  public init(lightFill: RGBA, darkFill: RGBA, lightLine: RGBA, darkLine: RGBA) {
    self.lightFill = lightFill
    self.darkFill = darkFill
    self.lightLine = lightLine
    self.darkLine = darkLine
  }

  public static let ravenh = PagePalette(
    lightFill: RGBA(hex: 0xFFFFFF),
    darkFill: RGBA(hex: 0x2B2B2B),
    lightLine: RGBA(0, 0, 0, 0.16),
    darkLine: RGBA(1, 1, 1, 0.17))
}

/// A procedural paper: a pattern on a light or dark page. The strings are ravenh's stored
/// template strings, so the same names are understood (`init(string:)`):
///
///     "blank"  "grid"  "lined"          light
///     "dark"   "grid-dark"  "lined-dark"   dark ("dark" is blank dark; any "-dark" suffix is dark)
///
/// Anything else, and the empty string, is blank light for the pattern (ravenh: unknown pattern
/// = no ruling; the fill still follows the "dark" / "-dark" spelling).
public struct PageTemplate: Hashable {
  public enum Pattern: String, CaseIterable { case blank, grid, lined }
  public enum Tone: String, CaseIterable { case light, dark }

  public var pattern: Pattern
  public var tone: Tone

  public init(pattern: Pattern, tone: Tone) {
    self.pattern = pattern
    self.tone = tone
  }

  /// ravenh's `PageBackground(template:)` parse, rule for rule.
  public init(string raw: String) {
    let template = raw.isEmpty ? "blank" : raw
    let dark = template == "dark" || template.hasSuffix("-dark")
    let name = template == "dark" ? "blank" : (template.hasSuffix("-dark") ? String(template.dropLast("-dark".count)) : template)
    self.init(pattern: Pattern(rawValue: name) ?? .blank, tone: dark ? .dark : .light)
  }

  public static let blankLight = PageTemplate(pattern: .blank, tone: .light)
  public static let gridLight = PageTemplate(pattern: .grid, tone: .light)
  public static let blankDark = PageTemplate(pattern: .blank, tone: .dark)
  public static let gridDark = PageTemplate(pattern: .grid, tone: .dark)
  public static let linedLight = PageTemplate(pattern: .lined, tone: .light)
  public static let linedDark = PageTemplate(pattern: .lined, tone: .dark)

  /// Every template ravenink draws: ravenh's four, then the legacy lined pair.
  public static let all: [PageTemplate] = [.blankLight, .gridLight, .blankDark, .gridDark, .linedLight, .linedDark]

  /// What the picker offers, ravenh's `PageTemplate.all`: blank and grid, light and dark. Like
  /// ravenh, lined is not offered for new pages, but a page that has it still draws it.
  public static let picker: [PageTemplate] = [.blankLight, .gridLight, .blankDark, .gridDark]

  /// The canonical stored string (what ravenh writes): "blank", "grid", "lined", "dark",
  /// "grid-dark", "lined-dark".
  public var string: String {
    switch (pattern, tone) {
    case (_, .light): return pattern.rawValue
    case (.blank, .dark): return "dark"
    case (_, .dark): return pattern.rawValue + "-dark"
    }
  }

  /// ravenh's picker label: "blank light", "grid dark", ...
  public var label: String { "\(pattern.rawValue) \(tone.rawValue)" }

  public var isDark: Bool { tone == .dark }

  /// The paper for a page `pageWidth` units wide: the fill and the ruling at `grid`'s pitch.
  public func paper(pageWidth: Double, grid: PageGrid = .goodNotes, palette: PagePalette = .ravenh) -> PaperSpec {
    let fill = isDark ? palette.darkFill : palette.lightFill
    let line = isDark ? palette.darkLine : palette.lightLine
    let spacing = grid.pitch(pageWidth: pageWidth)
    let width = grid.lineWidth(pageWidth: pageWidth)
    switch pattern {
    case .blank: return PaperSpec(fill: fill, ruling: .none)
    case .grid: return PaperSpec(fill: fill, ruling: .grid(spacing: spacing, lineWidth: width, color: line))
    case .lined: return PaperSpec(fill: fill, ruling: .lined(spacing: spacing, lineWidth: width, color: line))
    }
  }
}

extension PageTemplate {
  /// Whether `string` is exactly what `string` writes for one of the six templates (the stored form; ravenh's parser accepts more).
  public static func isCanonical(_ string: String) -> Bool { all.contains { $0.string == string } }

  /// The grid line colour of grid dark as steps 2-6 wrote it (before ravenh's templates).
  static let legacyGridDarkLine = RGBA(hex: 0x4A4A4F)

  /// The template whose paper on a page `pageWidth` wide is `paper`, as a stored copy would have it: colours
  /// compared as 8-bit channels (a file keeps no more), spacing and line width within 2 % (version 1 files
  /// were written with a line width of 0.7 where the template's is 0.705). Nil for any other paper.
  /// Notebook files without template strings (`NotebookArchive` version 1) use it to give their pages back.
  /// Steps 2-6 drew grid dark's lines in opaque #4A4A4F (`legacyGridDarkLine`), not ravenh's white at 17 %
  /// (#4F4F4F over the dark fill): their grid pages match grid dark too.
  public static func matching(_ paper: PaperSpec, pageWidth: Double) -> PageTemplate? {
    func same(_ a: RGBA, _ b: RGBA) -> Bool { InkColor(a) == InkColor(b) }
    func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 0.02 * max(abs(b), 1e-9) }
    for template in all {
      let candidate = template.paper(pageWidth: pageWidth)
      guard same(paper.fill, candidate.fill) else { continue }
      func lineMatches(_ c: RGBA, _ cc: RGBA) -> Bool {
        same(c, cc) || (template == .gridDark && same(c, legacyGridDarkLine))
      }
      switch (paper.ruling, candidate.ruling) {
      case (.none, .none):
        return template
      case (.grid(let s, let w, let c), .grid(let cs, let cw, let cc)), (.lined(let s, let w, let c), .lined(let cs, let cw, let cc)):
        if near(s, cs), near(w, cw), lineMatches(c, cc) { return template }
      default:
        continue
      }
    }
    return nil
  }
}

/// What sits under a page's content: the kind of background, and the factory that makes one from
/// ravenh's template string. An imported PDF page is one more case here (drawn by its own layer, `PDFLayerDecorator`); the
/// renderer keeps asking the page for a `PaperSpec` and never learns the kinds.
public enum PageBackground: Hashable {
  /// A procedural paper from a template.
  case template(PageTemplate)
  /// A paper described directly (tests, special pages).
  case custom(PaperSpec)
  /// One page of a PDF the notebook keeps (an asset, by hash, and the page's index in it). Its paper is the white sheet the PDF is
  /// drawn on; the PDF's own pixels come from the PDF layer, rasterised by tile at the zoom in view.
  case pdf(PDFPageRef)

  /// The factory: ravenh's template string in (empty or unknown = blank), a background out.
  public init(templateString: String) { self = .template(PageTemplate(string: templateString)) }

  public var template: PageTemplate? {
    if case .template(let t) = self { return t }
    return nil
  }

  /// The PDF page this background shows; nil for any other.
  public var pdfPage: PDFPageRef? {
    if case .pdf(let ref) = self { return ref }
    return nil
  }

  public var isPDF: Bool { pdfPage != nil }

  /// The template's string; nil for a background that is not a template.
  public var templateString: String? { template?.string }

  /// The white sheet under an imported PDF page (PDF pages are drawn opaque on white, as every PDF viewer shows them).
  public static let pdfPaper = PaperSpec(fill: RGBA(hex: 0xFFFFFF), ruling: .none)

  public func paper(pageWidth: Double) -> PaperSpec {
    switch self {
    case .template(let t): return t.paper(pageWidth: pageWidth)
    case .custom(let paper): return paper
    case .pdf: return Self.pdfPaper
    }
  }
}
