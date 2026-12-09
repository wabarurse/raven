import Combine
import Foundation
import PencilKit
import UIKit

// The writing-feel preferences (plan `.claude/plans/2026-11-17-ravenh-goodnotes-feel.md`,
// decisions D2–D4). Every default is ONE constant in `InkPreferences.Defaults`;
// every choice is also a row in Settings → "pencil" and the eraser popover.

/// Whole strokes (GoodNotes' stroke eraser) or only the part under the tip
/// (its precision eraser).
enum EraserMode: String, CaseIterable, Identifiable {
  case stroke, partial
  var id: String { rawValue }
  var label: String { self == .stroke ? "whole stroke" : "partial" }
}

/// Three tip sizes: the tip's diameter in PAGE points (it grows on screen as you zoom in).
enum EraserSize: String, CaseIterable, Identifiable {
  case small, medium, large
  var id: String { rawValue }
  var width: CGFloat {
    switch self {
    // Partial erase is PencilKit's `.fixedWidthBitmap`, whose widths start at
    // 16.4 pt: every size sits inside its range, so the circle shown while
    // erasing is the true erased area in both modes.
    case .small: return 17
    case .medium: return 28
    case .large: return 48
    }
  }
}

/// The eraser in hand, as the canvas needs it.
struct EraserConfig: Equatable {
  var mode: EraserMode = .stroke
  var size: EraserSize = .medium

  var width: CGFloat { size.width }
  /// Partial erase is PencilKit's own `.fixedWidthBitmap` eraser (its coalesced
  /// touches, incremental rendering, pixel-exact masks). PencilKit's whole-stroke
  /// `.vector` eraser has no size, so whole-stroke erase is ravenh's
  /// `StrokeEraser`, which erases everything within the tip's radius.
  var usesPencilKit: Bool { mode == .partial }

  /// The tip's radius in PAGE points — what the overlay eraser (`StrokeEraser`)
  /// hit-tests with; the same at every zoom (the canvas is in page coordinates).
  var pageRadius: CGFloat { width / 2 }
  /// The tip's radius on screen at rest, in the page view's coordinates (the
  /// ring): the page radius × the baked zoom.
  func viewRadius(displayScale: CGFloat) -> CGFloat { pageRadius * displayScale }

  /// The `PKEraserTool` for partial erase: `.fixedWidthBitmap` (iOS 16.4+)
  /// erases a constant-width path. (`.vector`, kept for completeness, has no width.)
  /// `toolWidth` is in the units PencilKit measures it in (see
  /// `HnotePageView.eraserToolWidth`); the default is the page width.
  func pencilKitTool(toolWidth: CGFloat? = nil) -> PKEraserTool {
    let type: PKEraserTool.EraserType = mode == .stroke ? .vector : .fixedWidthBitmap
    let w = toolWidth ?? width
    let range = type.validWidthRange
    let clamped = min(max(w, range.lowerBound), range.upperBound)
    return PKEraserTool(type, width: clamped)
  }
}

/// What a Pencil double-tap or squeeze does (`UIPencilInteraction.preferredTapAction`
/// / `preferredSqueezeAction`, the user's Settings → Apple Pencil choice).
enum PencilShortcut: Equatable {
  case toggleEraser, previousTool, showColors, showInkAttributes, ignore
}

@MainActor
final class InkPreferences: ObservableObject {
  /// The plan's defaults (D2–D4), in one place.
  enum Defaults {
    static let eraserMode = EraserMode.stroke
    static let eraserSize = EraserSize.medium
    /// D2: after erasing / lassoing, stay on that tool (GoodNotes' Auto-Deselect off).
    static let autoReturn = false
    /// D3: scribble-to-erase off until the owner tries it.
    static let scribbleToErase = false
    /// D4: Pencil double-tap / squeeze follow the system preference.
    static let pencilFollowsSystem = true
  }

  enum Key {
    static let eraserMode = "ravenh.eraser.mode"
    static let eraserSize = "ravenh.eraser.size"
    static let autoReturn = "ravenh.autoReturn"
    static let scribbleToErase = "ravenh.scribbleToErase"
    static let pencilFollowsSystem = "ravenh.pencilFollowsSystem"
    static let all = [eraserMode, eraserSize, autoReturn, scribbleToErase, pencilFollowsSystem]
  }

  private let defaults: UserDefaults

  @Published var eraserMode: EraserMode { didSet { defaults.set(eraserMode.rawValue, forKey: Key.eraserMode) } }
  @Published var eraserSize: EraserSize { didSet { defaults.set(eraserSize.rawValue, forKey: Key.eraserSize) } }
  @Published var autoReturn: Bool { didSet { defaults.set(autoReturn, forKey: Key.autoReturn) } }
  @Published var scribbleToErase: Bool { didSet { defaults.set(scribbleToErase, forKey: Key.scribbleToErase) } }
  /// Off: a double-tap always toggles pen ↔ eraser, whatever the system says.
  @Published var pencilFollowsSystem: Bool { didSet { defaults.set(pencilFollowsSystem, forKey: Key.pencilFollowsSystem) } }

  static let shared = InkPreferences()

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    eraserMode = defaults.string(forKey: Key.eraserMode).flatMap(EraserMode.init(rawValue:)) ?? Defaults.eraserMode
    eraserSize = defaults.string(forKey: Key.eraserSize).flatMap(EraserSize.init(rawValue:)) ?? Defaults.eraserSize
    // `bool(forKey:)` also reads a launch argument's "1" / "YES" string.
    func flag(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key) }
    autoReturn = flag(Key.autoReturn, Defaults.autoReturn)
    scribbleToErase = flag(Key.scribbleToErase, Defaults.scribbleToErase)
    pencilFollowsSystem = flag(Key.pencilFollowsSystem, Defaults.pencilFollowsSystem)
  }

  var eraser: EraserConfig { EraserConfig(mode: eraserMode, size: eraserSize) }

  /// Maps the system's Apple Pencil preference to what ravenh does.
  func shortcut(for system: UIPencilPreferredAction) -> PencilShortcut {
    guard pencilFollowsSystem else { return .toggleEraser }
    switch system {
    case .switchEraser: return .toggleEraser
    case .switchPrevious: return .previousTool
    case .showColorPalette: return .showColors
    case .showInkAttributes: return .showInkAttributes
    case .ignore: return .ignore
    default:
      // iOS 17.5+: show contextual palette → our colours; run system shortcut is the system's.
      if #available(iOS 17.5, *), system == .showContextualPalette { return .showColors }
      return .ignore
    }
  }

  static func reset(_ defaults: UserDefaults = .standard) {
    for key in Key.all { defaults.removeObject(forKey: key) }
  }
}
