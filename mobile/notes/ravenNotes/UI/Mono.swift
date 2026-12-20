import SwiftUI

// The small pieces of direction D's look (ravenink's "Mono" chrome): round outlined buttons, the filter pill, the
// uppercase group label, the toast. Colours come from `Theme`, never a hex here.

/// `.rb`: a round button with a thin ring (40pt, or 34pt small); `solid` is the white one.
struct RoundButton: View {
  let icon: String
  let label: String
  var small = false
  var solid = false
  var iconSize: CGFloat = 18
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      LucideIcon(name: icon, size: iconSize, strokeWidth: 1.7)
        .foregroundStyle(solid ? Theme.onAccent : Theme.strong)
        .frame(width: small ? 34 : 40, height: small ? 34 : 40)
        .background(Circle().fill(solid ? Theme.strong : Color.clear))
        .overlay(Circle().strokeBorder(solid ? Theme.strong : Theme.ring, lineWidth: 1))
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(FlatPressStyle())
    .accessibilityLabel(label)
  }
}

/// A bare nav icon: 44pt hit area, the glyph in `Theme.icon`.
struct NavIconButton: View {
  let icon: String
  let label: String
  var size: CGFloat = 21
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      LucideIcon(name: icon, size: size, strokeWidth: 1.7).foregroundStyle(Theme.icon).frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .buttonStyle(FlatPressStyle())
    .accessibilityLabel(label)
  }
}

/// Mono's press: a short dip of opacity, no highlight and no scale.
struct FlatPressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? 0.6 : 1).animation(.easeOut(duration: 0.12), value: configuration.isPressed)
  }
}

/// `.pill`: the library's two filters. Selected = white fill, black text.
struct FilterPill: View {
  let title: String
  var count: Int?
  var icon: String?
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if let icon { LucideIcon(name: icon, size: 14, strokeWidth: 1.8) }
        Text(title)
        if let count { Text("\(count)").foregroundStyle(selected ? Color(hex: "#555555") : Theme.dim) }
      }
      .font(.system(size: 13))
      .foregroundStyle(selected ? Theme.onAccent : Theme.muted)
      .padding(.horizontal, 13).frame(height: 30)
      .background(Capsule().fill(selected ? Theme.strong : Color.clear))
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(FlatPressStyle())
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// `.grp`: "PINNED 2", twelve points, letter-spaced, grey.
struct GroupLabel: View {
  let title: String
  var count: Int?
  var trailing: (title: String, identifier: String, action: () -> Void)?

  var body: some View {
    HStack(spacing: 8) {
      Text(title.uppercased()).tracking(1)
      if let count { Text("\(count)").foregroundStyle(Theme.dim) }
      Spacer(minLength: 0)
      if let trailing {
        Button(action: trailing.action) {
          Text(trailing.title).font(.system(size: 13)).underline().foregroundStyle(Theme.icon).frame(minHeight: 32)
        }
        .buttonStyle(FlatPressStyle())
        .accessibilityIdentifier(trailing.identifier)
      }
    }
    .font(.system(size: 12))
    .foregroundStyle(Theme.muted)
    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }
}

/// `.pd-toast`: a capsule near the bottom with a message and an optional action ("Undo").
struct ToastView: View {
  let toast: Toast
  let onAction: () -> Void

  var body: some View {
    HStack(spacing: 14) {
      Text(toast.message).font(.system(size: 14)).foregroundStyle(Theme.strong).lineLimit(1).truncationMode(.middle)
      if let title = toast.actionTitle {
        Button(action: onAction) {
          Text(title).font(.system(size: 14, weight: .bold)).underline().foregroundStyle(Theme.strong).frame(minHeight: 42)
        }
        .buttonStyle(FlatPressStyle())
        .accessibilityIdentifier("toast-action")
      }
    }
    .padding(.horizontal, 18).frame(minHeight: 42)
    .background(Capsule().fill(Theme.hover))
    .overlay(Capsule().strokeBorder(Theme.ring))
    .shadow(color: Theme.shadow, radius: 12, y: 6)
    .padding(.horizontal, 16)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("toast")
  }
}
