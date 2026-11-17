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

/// Three tip sizes, in screen points (the tip's diameter at any zoom).
enum EraserSize: String, CaseIterable, Identifiable {
  case small, medium, large
  var id: String { rawValue }
  var width: CGFloat {
    switch self {
    case .small: return 8
    case .medium: return 18
    case .large: return 36
    }
  }
}

/// What the eraser may remove. `.everything` is PencilKit's own eraser (the
/// fast path); a filter switches to ravenh's incremental eraser (`StrokeEraser`).
enum EraserFilter: String, CaseIterable, Identifiable {
  case everything, highlighterOnly, penOnly
  var id: String { rawValue }
  var label: String {
    switch self {
    case .everything: return "everything"
    case .highlighterOnly: return "highlighter only"
    case .penOnly: return "pen only"
    }
  }
  func erases(_ ink: PKInk.InkType) -> Bool {
    switch self {
    case .everything: return true
    case .highlighterOnly: return ink == .marker
    case .penOnly: return ink != .marker
    }
  }
}

/// The eraser in hand, as the canvas needs it.
struct EraserConfig: Equatable {
  var mode: EraserMode = .stroke
  var size: EraserSize = .medium
  var filter: EraserFilter = .everything

  var width: CGFloat { size.width }
  /// PencilKit's own eraser handles the unfiltered case end to end (its
  /// coalesced touches, incremental rendering, immediate start).
  var usesPencilKit: Bool { filter == .everything }

  /// The `PKEraserTool` for the unfiltered case: `.vector` deletes whole
  /// strokes, `.fixedWidthBitmap` (iOS 16.4+) erases a constant-width path.
  /// `width` is in canvas points, which at rest are screen points.
  func pencilKitTool(displayWidth: CGFloat? = nil) -> PKEraserTool {
    let type: PKEraserTool.EraserType = mode == .stroke ? .vector : .fixedWidthBitmap
    let w = displayWidth ?? width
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
    static let eraserFilter = EraserFilter.everything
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
    static let eraserFilter = "ravenh.eraser.filter"
    static let autoReturn = "ravenh.autoReturn"
    static let scribbleToErase = "ravenh.scribbleToErase"
    static let pencilFollowsSystem = "ravenh.pencilFollowsSystem"
    static let all = [eraserMode, eraserSize, eraserFilter, autoReturn, scribbleToErase, pencilFollowsSystem]
  }

  private let defaults: UserDefaults

  @Published var eraserMode: EraserMode { didSet { defaults.set(eraserMode.rawValue, forKey: Key.eraserMode) } }
  @Published var eraserSize: EraserSize { didSet { defaults.set(eraserSize.rawValue, forKey: Key.eraserSize) } }
  @Published var eraserFilter: EraserFilter { didSet { defaults.set(eraserFilter.rawValue, forKey: Key.eraserFilter) } }
  @Published var autoReturn: Bool { didSet { defaults.set(autoReturn, forKey: Key.autoReturn) } }
  @Published var scribbleToErase: Bool { didSet { defaults.set(scribbleToErase, forKey: Key.scribbleToErase) } }
  /// Off: a double-tap always toggles pen ↔ eraser, whatever the system says.
  @Published var pencilFollowsSystem: Bool { didSet { defaults.set(pencilFollowsSystem, forKey: Key.pencilFollowsSystem) } }

  static let shared = InkPreferences()

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    eraserMode = defaults.string(forKey: Key.eraserMode).flatMap(EraserMode.init(rawValue:)) ?? Defaults.eraserMode
    eraserSize = defaults.string(forKey: Key.eraserSize).flatMap(EraserSize.init(rawValue:)) ?? Defaults.eraserSize
    eraserFilter = defaults.string(forKey: Key.eraserFilter).flatMap(EraserFilter.init(rawValue:)) ?? Defaults.eraserFilter
    // `bool(forKey:)` also reads a launch argument's "1" / "YES" string.
    func flag(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key) }
    autoReturn = flag(Key.autoReturn, Defaults.autoReturn)
    scribbleToErase = flag(Key.scribbleToErase, Defaults.scribbleToErase)
    pencilFollowsSystem = flag(Key.pencilFollowsSystem, Defaults.pencilFollowsSystem)
  }

  var eraser: EraserConfig { EraserConfig(mode: eraserMode, size: eraserSize, filter: eraserFilter) }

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
