import PencilKit
import UIKit

/// The stroke layer's vocabulary. A `Pen` is what the user picked (nib, colour,
/// width); `PenFactory` turns it into the PencilKit tool for a page at its
/// current zoom. PencilKit owns the strokes themselves (`PKStroke`: points
/// with pressure-driven size, smoothing, rendering); this layer only decides
/// how a pick maps onto PencilKit, so a different nib — or, later, a custom
/// stroke renderer — plugs in here without touching pages or the notebook.
struct Pen: Equatable {
  var nib: PenNib
  var colorHex: String
  /// Nominal width in page points at zoom 1 (the toolbar's thin/medium/thick).
  var width: CGFloat

  static let `default` = Pen(nib: .fountain, colorHex: CanvasPalette.inks[0].hex, width: 2)
}

/// How a nib maps onto PencilKit (strategy). PencilKit exposes no pressure
/// curve or tip-sharpness knob — only the ink type and a base width — so each
/// nib is a choice of ink type plus a width calibration.
enum PenNib: String, CaseIterable, Equatable, Codable {
  /// The pen tool's nibs (the highlighter has its own toolbar tool, D5).
  static let penNibs: [PenNib] = [.fountain, .calligraphy, .monoline]

  /// GoodNotes' fountain pen at 100 % tip sharpness / 50 % pressure
  /// sensitivity, approximated with PencilKit's `.pen`: crisp edges and round
  /// ends with a moderate, pressure- and speed-driven taper. PencilKit's own
  /// `.fountainPen` is NOT used for it: that ink is calligraphic — its width
  /// follows the Pencil's azimuth like a chisel — which reads as a flat nib
  /// rather than GoodNotes' sharp, round-ish tip.
  case fountain
  /// PencilKit's calligraphic fountain pen (azimuth-sensitive chisel).
  case calligraphy
  /// Constant width, no pressure response (iOS 17 `.monoline`).
  case monoline
  /// A translucent, wide highlighter (PencilKit's `.marker`).
  case highlighter

  /// What the toolbar / preset editor calls it.
  var label: String {
    switch self {
    case .fountain: return "fountain pen"
    case .calligraphy: return "calligraphy"
    case .monoline: return "ball pen"
    case .highlighter: return "highlighter"
    }
  }

  /// Fits the pen popover's segmented control.
  var shortLabel: String {
    switch self {
    case .fountain: return "fountain"
    case .calligraphy: return "chisel"
    case .monoline: return "ball"
    case .highlighter: return "marker"
    }
  }

  var inkType: PKInkingTool.InkType {
    switch self {
    case .fountain: return .pen
    case .calligraphy: return .fountainPen
    case .monoline: return .monoline
    case .highlighter: return .marker
    }
  }

  /// PencilKit's base width for a nominal width. `.pen` at its default
  /// pressure renders a touch heavier than its nominal width; GoodNotes'
  /// 100 %-sharp fountain line is fine, so the base is pulled in slightly,
  /// staying inside the ink's valid range.
  func pencilKitWidth(nominal: CGFloat) -> CGFloat {
    let scaled: CGFloat
    switch self {
    case .fountain: scaled = nominal * 0.85
    case .calligraphy, .monoline: scaled = nominal
    // A highlighter swipe covers a line of handwriting at the same slider value.
    case .highlighter: scaled = nominal * 3
    }
    return min(max(scaled, inkType.validWidthRange.lowerBound), inkType.validWidthRange.upperBound)
  }
}

/// Factory: the one place a `PKInkingTool` is built.
enum PenFactory {
  /// `displayScale` is the page's baked zoom — drawing coordinates are zoomed,
  /// so the tool's width is too (a stroke keeps its size relative to the page).
  static func tool(for pen: Pen, displayScale: CGFloat) -> PKInkingTool {
    let color = UIColor(hexString: pen.colorHex) ?? .black
    let base = pen.nib.pencilKitWidth(nominal: pen.width)
    let range = pen.nib.inkType.validWidthRange
    let width = min(max(base * displayScale, range.lowerBound), range.upperBound)
    return PKInkingTool(pen.nib.inkType, color: color, width: width)
  }
}
