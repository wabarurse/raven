import SwiftUI

/// The raven app's design tokens (shared/ui/src/styles/workspace.css +
/// mobile/raven/src/mobile.css), as the Swift side of the same look. raven is a
/// dark-only app (`<meta name="color-scheme" content="dark">`, fixed hex
/// values with no light variant), so these are the same colours under the
/// light and the dark system appearance.
enum Theme {
  // --workspace-* (workspace.css / mobile.css :root)
  static let bg = Color(hex: "#1e1e1e")        // --workspace-bg: layers, headers, toolbar, page manager
  static let panel = Color(hex: "#262626")     // --workspace-panel: the list screen, sheets, menus
  static let hover = Color(hex: "#333333")     // --workspace-hover: pressed icons, pills, chips
  static let text = Color(hex: "#dadada")      // --workspace-text
  static let muted = Color(hex: "#999999")     // --workspace-muted
  static let border = Color(hex: "#303030")    // --workspace-border
  static let accent = Color(hex: "#a88bfa")    // --workspace-accent (violet)

  // mobile.css one-offs
  static let canvas = Color(hex: "#171717")    // .mobile-hnote
  static let icon = Color(hex: "#c4c4c4")      // .mobile-icon / .mobile-tool / .mobile-formatting button
  static let onAccent = Color(hex: "#111111")  // text on an accent fill (.mobile-tool[aria-pressed])
  static let destructive = Color(hex: "#f87171") // .mobile-row.is-destructive / .mobile-chip.is-destructive
  static let errorText = Color(hex: "#fca5a5") // .mobile-error-text
  static let grab = Color(hex: "#555555")      // .mobile-sheet-grab / .mobile-toggle off
  static let thumbLabel = Color(hex: "#a3a3a3") // .mobile-page-thumb / .mobile-page-actions > span
  static let button = Color(hex: "#363636")    // .knowledge-button (settings)
  static let backdrop = Color.black.opacity(0.6) // .mobile-backdrop
  static let menuHighlight = Color.white.opacity(0.08) // .knowledge-context-menu [role=menuitem]:hover (#ffffff14)
  static let swatchRing = Color.white.opacity(0.25) // .mobile-swatch inset ring
  static let pageDark = Color(hex: "#1c1c1e")  // .mobile-page-image[data-template=dark]
  static let gridLight = Color.black.opacity(0.16)
  static let gridDark = Color.white.opacity(0.22)

  // Radii (px → pt, 1:1 like CSS px on iOS)
  static let radiusRow: CGFloat = 4       // .knowledge-file-row
  static let radiusIcon: CGFloat = 5      // .knowledge-icon
  static let radiusMenu: CGFloat = 6      // .knowledge-context-menu
  static let radiusTool: CGFloat = 8      // .mobile-tool / .mobile-pill-button / .mobile-chip
  static let radiusSheet: CGFloat = 16    // .mobile-sheet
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

extension Color {
  init(hex: String) {
    var value: UInt64 = 0
    Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&value)
    self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
  }
}
