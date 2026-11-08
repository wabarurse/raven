import UIKit

/// The canvas's colours, in one place. The app installs its theme here at
/// launch (`CanvasPalette.current = …` from the chrome's `Theme.UIKit`
/// twins), so the canvas never imports SwiftUI tokens; the defaults below
/// stand alone (tests, previews) and match the user's GoodNotes sample.
/// Install before the first notebook opens: pages snapshot it when their
/// template is set (tile threads never read this mutable global).
struct CanvasPalette {
  /// Behind the pages (the scroll view's ground).
  var ground: UIColor
  /// Secondary glyphs drawn on the ground ("pull to add page").
  var hint: UIColor
  var pageLight: UIColor
  /// GoodNotes' soft charcoal page.
  var pageDark: UIColor
  var gridLineLight: UIColor
  var gridLineDark: UIColor
  /// Selection chrome drawn on the canvas — the lasso outline, the selection
  /// border and its handles, the armed "release to add page" hint: raven violet.
  var accent: UIColor = UIColor(hexString: "#b39dfb") ?? .systemPurple

  /// Defaults: page #2b2b2b (as the chrome's `Theme.Palette.pageDark`); the
  /// dark grid alpha reproduces the sample's line-to-page contrast (≈ #58585a
  /// lines on #333333).
  static let standard = CanvasPalette(
    ground: UIColor(hexString: "#222224") ?? UIColor(white: 0.13, alpha: 1),
    hint: UIColor(hexString: "#9a9aa0") ?? UIColor(white: 0.6, alpha: 1),
    pageLight: .white,
    pageDark: UIColor(hexString: "#2b2b2b") ?? UIColor(white: 0.17, alpha: 1),
    gridLineLight: UIColor.black.withAlphaComponent(0.16),
    gridLineDark: UIColor.white.withAlphaComponent(0.17))

  @MainActor static var current = CanvasPalette.standard

  /// The pen swatches, in toolbar order, measured from the sample. White first:
  /// it is the one that reads on the dark page; black stays for light pages.
  static let inks: [(label: String, hex: String)] = [
    ("white", "#F3F3F3"),
    ("black", "#000000"),
    ("orange", "#F7B382"),
    ("blue", "#65B4F1"),
    ("pink", "#FC7E9C"),
    ("red", "#E11D2E"),
    ("green", "#15803D"),
  ]
}
