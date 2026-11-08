import SwiftUI

/// The design tokens. Started as raven's workspace.css / mobile.css values;
/// since 2026-11-08 the palette is a softer, lifted charcoal (GoodNotes' dark
/// mode, not raven's near-black): every surface sits a step above the one
/// behind it — canvas ground < chrome < panels < raised controls — with warm
/// greys and enough luminance between them that the layers read without
/// borders doing all the work. Still dark-only (same hex under both system
/// appearances); still raven's violet accent. Change a colour here, never at
/// the call site — the canvas reads its colours through `Theme.UIKit`
/// (installed into the canvas layer's `CanvasPalette` at launch).
enum Theme {
  // Surfaces, back to front
  static let canvas = Color(hex: Palette.ground)    // behind the pages (notebook ground)
  static let bg = Color(hex: Palette.chrome)        // headers, toolbar, tab strip, page manager
  static let panel = Color(hex: Palette.panel)      // the library, sheets, menus
  static let hover = Color(hex: Palette.raised)     // pressed icons, pills, chips, the active tab
  static let button = Color(hex: Palette.button)    // settings' small grey button
  static let border = Color(hex: Palette.border)    // hairlines

  // Content
  static let text = Color(hex: "#ececec")
  static let muted = Color(hex: "#a3a3a8")
  static let icon = Color(hex: "#cfcfd3")            // toolbar / icon glyphs
  static let thumbLabel = Color(hex: "#b0b0b5")      // page numbers, "n selected"
  static let accent = Color(hex: "#b39dfb")          // raven violet, lifted a touch for the lighter ground
  static let onAccent = Color(hex: "#1b1b1f")        // text / glyphs on an accent fill
  static let destructive = Color(hex: "#f58b8b")
  static let errorText = Color(hex: "#fcb0b0")
  static let grab = Color(hex: "#6b6b70")            // sheet grab handle, toggle off
  static let backdrop = Color.black.opacity(0.42)    // behind sheets — dims, doesn't black out
  static let menuHighlight = Color.white.opacity(0.08)
  static let swatchRing = Color.white.opacity(0.28)
  static let shadow = Color.black.opacity(0.28)      // page thumbnails, menus
  /// GoodNotes' selection blue: selected page thumbnails, their check badge
  /// and the select-pages sheet's actions. The violet accent stays raven's
  /// "current / pressed" colour.
  static let selection = Color(hex: Palette.selection)
  static let selectionDestructive = Color(hex: "#ff453a") // the select-pages "trash"
  static let thumbBorder = Color.white.opacity(0.22) // the hairline round a page thumbnail

  // Paper (thumbnails here; the live canvas via `Theme.UIKit`)
  static let pageLight = Color(hex: Palette.pageLight)
  static let pageDark = Color(hex: Palette.pageDark)
  static let gridLight = Color.black.opacity(Palette.gridLightAlpha)
  static let gridDark = Color.white.opacity(Palette.gridDarkAlpha)

  // Radii (px → pt, 1:1 like CSS px on iOS)
  static let radiusRow: CGFloat = 4       // .knowledge-file-row
  static let radiusIcon: CGFloat = 5      // .knowledge-icon
  static let radiusMenu: CGFloat = 6      // .knowledge-context-menu
  static let radiusTool: CGFloat = 8      // .mobile-tool / .mobile-pill-button / .mobile-chip
  static let radiusTab: CGFloat = 9       // the notebook tab strip
  static let radiusSheet: CGFloat = 16    // .mobile-sheet

  /// The raw values both the SwiftUI tokens above and the UIKit twins below
  /// are built from, so the chrome and the canvas can never drift apart.
  enum Palette {
    static let ground = "#222224"
    static let chrome = "#2a2a2c"
    static let panel = "#2d2d2f"
    static let raised = "#3a3a3d"
    static let button = "#444447"
    static let border = "#38383b"
    static let pageLight = "#ffffff"
    /// The "dark" templates' paper: the soft charcoal of the user's own
    /// GoodNotes pages (#2b2b2b), a step above the ground so a dark page
    /// still reads as a sheet of paper.
    static let pageDark = "#2b2b2b"
    static let hint = "#9a9aa0"
    static let selection = "#0a84ff"
    static let gridLightAlpha = 0.16
    /// White at 17% on #2b2b2b ≈ #4f4f4f: the same line-to-paper contrast as
    /// the user's GoodNotes sample (#58585a lines on #333333). Shared with the
    /// canvas through `UIKit.gridLineDark`.
    static let gridDarkAlpha = 0.17
  }

  /// UIKit twins for the canvas layer (it is UIKit, and it must not import
  /// SwiftUI tokens). `RavenhApp` installs them into `CanvasPalette.current`.
  enum UIKit {
    /// Everything the canvas layer paints, as one value.
    static var canvasPalette: CanvasPalette {
      CanvasPalette(ground: canvasGround, hint: canvasHint, pageLight: pageLight, pageDark: pageDark,
                    gridLineLight: gridLineLight, gridLineDark: gridLineDark)
    }
    static let canvasGround = UIColor(hex: Palette.ground)
    static let pageLight = UIColor(hex: Palette.pageLight)
    static let pageDark = UIColor(hex: Palette.pageDark)
    static let gridLineLight = UIColor.black.withAlphaComponent(Palette.gridLightAlpha)
    static let gridLineDark = UIColor.white.withAlphaComponent(Palette.gridDarkAlpha)
    static let canvasHint = UIColor(hex: Palette.hint)
  }
}

/// raven's type scale: the system font (`-apple-system, BlinkMacSystemFont,
/// system-ui`), sizes straight from the stylesheets.
enum Type {
  static let paneTitle = Font.system(size: 20, weight: .semibold)   // .mobile-pane-title
  static let row = Font.system(size: 16)                            // .knowledge-file-name (is-full) / .mobile-row
  static let rowSmall = Font.system(size: 12)                       // .mobile-row small / .knowledge-file-meta
  static let footer = Font.system(size: 13)                         // .knowledge-vault (is-full)
  static let sync = Font.system(size: 12)                           // .knowledge-sync
  static let empty = Font.system(size: 14)                          // .knowledge-empty-list (is-full)
  static let headerTitle = Font.system(size: 16, weight: .semibold) // .mobile-header-title
  static let saveState = Font.system(size: 10)                      // .mobile-hnote-heading .mobile-save-state
  static let textButton = Font.system(size: 16)                     // .mobile-text-button
  static let action = Font.system(size: 13)                         // .mobile-hnote-action / .mobile-chip
  static let count = Font.system(size: 11).monospacedDigit()        // .mobile-hnote-count
  static let widthLabel = Font.system(size: 9)                      // .mobile-width small
  static let sheetTitle = Font.system(size: 17, weight: .semibold)  // .mobile-sheet-header h2 / .mobile-list-header h1
  static let sheetMessage = Font.system(size: 13)                   // .mobile-sheet-header p
  static let pill = Font.system(size: 14, weight: .medium)          // .mobile-pill-button
  static let thumb = Font.system(size: 12)                          // .mobile-page-thumb
  static let pageNumber = Font.system(size: 15, weight: .semibold)  // under a page manager thumbnail
  static let pageAction = Font.system(size: 13)                     // select-pages action labels
  static let sheetButton = Font.system(size: 17)                    // select all / done / close
  static let tab = Font.system(size: 13, weight: .medium)           // a notebook tab's title
  static let check = Font.system(size: 13, weight: .semibold)       // .mobile-check
  static let error = Font.system(size: 13)                          // .mobile-error
  static let menuItem = Font.system(size: 16)                       // [role=menu] [role=menuitem] on the phone
  static let settingsH1 = Font.system(size: 20, weight: .semibold)  // .knowledge-settings h1
  static let settingsH2 = Font.system(size: 13, weight: .semibold)  // .knowledge-settings h2
  static let settingName = Font.system(size: 14)                    // .knowledge-setting-name
  static let settingDescription = Font.system(size: 12)             // .knowledge-setting-description
  static let settingControl = Font.system(size: 13)                 // .knowledge-button / settings inputs
}

/// No press feedback (mobile.css "No press feedback": no :active fill, no
/// dimmed icons): the label is drawn as-is while a finger is down.
struct PlainPressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label.contentShape(Rectangle()) }
}

extension ButtonStyle where Self == PlainPressStyle {
  static var raven: PlainPressStyle { PlainPressStyle() }
}

extension View {
  /// `.disabled` plus the stylesheet's opacity for a disabled control.
  func ravenDisabled(_ disabled: Bool, opacity: Double = 0.4) -> some View {
    self.disabled(disabled).opacity(disabled ? opacity : 1)
  }
}

extension UIColor {
  convenience init(hex: String) {
    var value: UInt64 = 0
    Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&value)
    self.init(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
  }
}

extension Color {
  init(hex: String) {
    var value: UInt64 = 0
    Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&value)
    self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
  }
}
