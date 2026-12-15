import SwiftUI

/// The app's look (the owner-approved mockup, design G "Mono"): the chrome is black, white and neutral greys only. Selected is white (a white
/// fill, a white underline, a white ring); nothing is tinted. The ink swatches keep their colours (they ARE colours). Motion is short and flat:
/// 120-180 ms transform and opacity, no spring, no bounce.
enum Mono {
  static let bg = Color(hex: 0x000000)
  static let p1 = Color(hex: 0x0B0B0B)
  static let p2 = Color(hex: 0x141414)
  static let p3 = Color(hex: 0x1E1E1E)
  static let line = Color(hex: 0x2B2B2B)
  static let fg = Color.white
  static let muted = Color(hex: 0x8C8C8C)
  static let dim = Color(hex: 0x5E5E5E)
  static let navIcon = Color(hex: 0xC8C8C8)
  static let toolIcon = Color(hex: 0xB8B8B8)
  /// The ground behind the pages in a notebook.
  static let ground = Color(hex: 0x000000)
  static let outline = Color.white.opacity(0.15)

  /// The two curves every transition uses.
  static let quick = Animation.easeOut(duration: 0.12)
  static let smooth = Animation.easeOut(duration: 0.18)

  static func title(_ size: CGFloat = 15) -> Font { .system(size: size, weight: .semibold) }
  static func body(_ size: CGFloat = 13) -> Font { .system(size: size) }
  static func caption(_ size: CGFloat = 12) -> Font { .system(size: size) }
}

extension Color {
  init(hex: UInt32, opacity: Double = 1) {
    self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: opacity)
  }
}

/// A button with no press highlight and no scale: pressed is a short dip of opacity.
struct FlatButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? 0.6 : 1).animation(Mono.quick, value: configuration.isPressed)
  }
}

/// A round or rounded icon button of the chrome: 44 x 44 for a finger, the icon drawn small.
struct IconButton: View {
  let icon: String
  var size: CGFloat = 21
  var color: Color = Mono.navIcon
  var enabled = true
  var identifier: String
  var label: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      InkIcon(name: icon, size: size).foregroundStyle(color).frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .buttonStyle(FlatButtonStyle())
    .disabled(!enabled)
    .opacity(enabled ? 1 : 0.35)
    .accessibilityIdentifier(identifier)
    .accessibilityLabel(label)
  }
}
