import SwiftUI
import UIKit

/// The design tokens: the raven app's values, straight from
/// `the former Capacitor app's src/mobile.css` (`:root` workspace variables) and
/// the former Svelte UI's `styles`. Dark-only, one accent (violet). Change a colour
/// here, never at the call site; UIKit code (the editor) reads `Theme.UIKit`.
enum Theme {
  // Surfaces
  static let bg = Color(hex: Palette.bg)            // --workspace-bg: editor, headers
  static let panel = Color(hex: Palette.panel)      // --workspace-panel: the list, sheets, menus
  static let hover = Color(hex: Palette.hover)      // --workspace-hover: pressed icon tab, progress track
  static let border = Color(hex: Palette.border)    // --workspace-border: hairlines
  static let button = Color(hex: "#3a3a3a")         // .knowledge-button

  // Content
  static let text = Color(hex: Palette.text)        // --workspace-text
  static let muted = Color(hex: Palette.muted)      // --workspace-muted
  static let icon = Color(hex: "#c4c4c4")           // .mobile-icon
  static let accent = Color(hex: Palette.accent)    // --workspace-accent
  static let onAccent = Color(hex: "#14121a")       // .mobile-first-run-mark glyph
  static let destructive = Color(hex: "#f87171")    // .mobile-row.is-destructive
  static let errorText = Color(hex: "#fca5a5")      // .mobile-error
  static let grab = Color(hex: "#555555")           // .mobile-sheet-grab
  static let backdrop = Color.black.opacity(0.6)    // .mobile-backdrop
  static let shadow = Color.black.opacity(0.35)
  static let mark = Color(hex: Palette.accent).opacity(0.3) // .knowledge-file-name mark

  // Radii (px → pt, 1:1)
  static let radiusRow: CGFloat = 4       // .knowledge-file-row
  static let radiusIcon: CGFloat = 5      // .knowledge-icon
  static let radiusMenu: CGFloat = 6      // .knowledge-context-menu
  static let radiusTool: CGFloat = 8
  static let radiusSheet: CGFloat = 16    // .mobile-sheet

  enum Palette {
    static let bg = "#1e1e1e"
    static let panel = "#262626"
    static let hover = "#333333"
    static let text = "#dadada"
    static let muted = "#999999"
    static let border = "#303030"
    static let accent = "#a88bfa"
  }

  /// UIKit twins for the editor (TextKit attributes take `UIColor`).
  enum UIKit {
    static let bg = UIColor(hex: Palette.bg)
    static let panel = UIColor(hex: Palette.panel)
    static let hover = UIColor(hex: Palette.hover)
    static let text = UIColor(hex: Palette.text)
    static let muted = UIColor(hex: Palette.muted)
    static let border = UIColor(hex: Palette.border)
    static let accent = UIColor(hex: Palette.accent)
  }
}

/// raven's type scale: the system font, sizes straight from the stylesheets.
enum Type {
  static let paneTitle = Font.system(size: 20, weight: .semibold)   // .mobile-pane-title
  static let row = Font.system(size: 16)                            // .knowledge-file-name (is-full) / .mobile-row
  static let rowSmall = Font.system(size: 12)                       // .mobile-row small / .knowledge-file-meta
  static let footer = Font.system(size: 13)                         // .knowledge-vault (is-full)
  static let sync = Font.system(size: 12)                           // .knowledge-sync
  static let empty = Font.system(size: 14)                          // .knowledge-empty-list (is-full)
  static let headerTitle = Font.system(size: 16, weight: .semibold) // .mobile-header-title
  static let textButton = Font.system(size: 16)                     // .mobile-text-button
  static let sheetTitle = Font.system(size: 17, weight: .semibold)  // .mobile-sheet-header h2
  static let sheetMessage = Font.system(size: 13)                   // .mobile-sheet-header p
  static let error = Font.system(size: 13)                          // .mobile-error
  static let menuItem = Font.system(size: 16)                       // [role=menu] [role=menuitem] on the phone
  static let sectionLabel = Font.system(size: 11, weight: .semibold) // .knowledge-section-label / .attachment-section
  static let search = Font.system(size: 16)                         // .knowledge-search input (is-full)
  static let settingsLabel = Font.system(size: 12)                  // .mobile-settings-label
  static let settingsValue = Font.system(size: 14)                  // .mobile-settings-value
  static let firstRunTitle = Font.system(size: 19, weight: .semibold) // .mobile-first-run h1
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
