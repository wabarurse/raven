import SwiftUI
import UIKit

/// The design tokens: ravenink's "Mono" look (`mobile/ink/ravenink/Theme/Mono.swift`, the owner-approved
/// direction D): black, white and neutral greys only. Selected is white (a white fill, a white pill), nothing
/// is tinted. Dark-only. Change a colour here, never at the call site; UIKit code (the editor) reads
/// `Theme.UIKit`.
enum Theme {
  // Surfaces
  static let bg = Color(hex: Palette.bg)            // the editor ground, headers
  static let panel = Color(hex: Palette.panel)      // the library, sheets, menus
  static let field = Color(hex: Palette.field)      // inputs, the search pill, grouped rows
  static let hover = Color(hex: Palette.hover)      // the selected row, the format pill, progress track
  static let border = Color(hex: Palette.border)    // hairlines
  static let ring = Color(hex: "#3a3a3a")           // round buttons' outline
  static let button = Color(hex: Palette.hover)

  // Content
  static let text = Color(hex: Palette.text)
  static let strong = Color.white                   // titles, the selected pill's fill
  static let muted = Color(hex: Palette.muted)
  static let dim = Color(hex: Palette.dim)
  static let icon = Color(hex: "#c8c8c8")           // nav icons
  static let tool = Color(hex: "#b8b8b8")           // the format pill's glyphs
  static let accent = Color.white
  static let onAccent = Color.black                 // a glyph on a white fill
  static let destructive = Color(hex: "#ff8a8a")
  static let errorText = Color(hex: "#ff8a8a")
  static let grab = Color(hex: "#555555")
  static let backdrop = Color.black.opacity(0.62)
  static let shadow = Color.black.opacity(0.6)
  static let mark = Color.white.opacity(0.2)        // a search hit's highlight

  // Radii
  static let radiusRow: CGFloat = 4
  static let radiusIcon: CGFloat = 5
  static let radiusMenu: CGFloat = 16
  static let radiusTool: CGFloat = 10
  static let radiusSheet: CGFloat = 16

  enum Palette {
    static let bg = "#000000"
    static let panel = "#0b0b0b"
    static let field = "#141414"
    static let hover = "#1e1e1e"
    static let text = "#e8e8e8"
    static let muted = "#8c8c8c"
    static let dim = "#5e5e5e"
    static let border = "#2b2b2b"
    static let accent = "#ffffff"
  }

  /// UIKit twins for the editor (TextKit attributes take `UIColor`).
  enum UIKit {
    static let bg = UIColor(hex: Palette.bg)
    static let panel = UIColor(hex: Palette.panel)
    static let field = UIColor(hex: Palette.field)
    static let hover = UIColor(hex: Palette.hover)
    static let text = UIColor(hex: Palette.text)
    static let strong = UIColor.white
    static let muted = UIColor(hex: Palette.muted)
    static let dim = UIColor(hex: Palette.dim)
    static let border = UIColor(hex: Palette.border)
    static let accent = UIColor.white
  }
}

/// raven's type scale: the system font, sizes straight from the stylesheets.
enum Type {
  static let paneTitle = Font.system(size: 26, weight: .bold)   // .mobile-pane-title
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
