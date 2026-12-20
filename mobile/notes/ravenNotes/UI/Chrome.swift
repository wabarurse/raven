import Combine
import SwiftUI

// The raven phone chrome (the former Capacitor app's mobile.css + components) in
// SwiftUI: header + back button, the icon/tool/pill/chip/row buttons, the
// bottom sheet and the action sheet built on it, the anchored row menu, the
// toggle, the sync pill. Each struct names the CSS class it reproduces.

// MARK: - Header

/// `.mobile-header`: back, then the heading, then actions; 48pt, bottom hairline.
struct ScreenHeader<Leading: View, Center: View, Trailing: View>: View {
  @ViewBuilder var leading: Leading
  @ViewBuilder var center: Center
  @ViewBuilder var trailing: Trailing

  var body: some View {
    HStack(spacing: 0) {
      leading
      center.frame(maxWidth: .infinity)
      trailing
    }
    .frame(minHeight: 48)
    .padding(.horizontal, 4)
    .background(Theme.bg)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
  }
}

/// `.mobile-text-button` with a chevron: the back control. The label hides on
/// a narrow screen (`@media (max-width: 600px) .mobile-hnote-back-label`).
struct BackButton: View {
  let label: String
  let accessibilityLabel: String
  let action: () -> Void
  @Environment(\.horizontalSizeClass) private var sizeClass

  var body: some View {
    Button(action: action) {
      HStack(spacing: 2) {
        LucideIcon(name: "chevron-left", size: 20)
        if sizeClass != .compact { Text(label) }
      }
      .font(Type.textButton)
      .foregroundStyle(Theme.accent)
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
    }
    .buttonStyle(.raven)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityIdentifier("back-button")
  }
}

/// `.mobile-text-button`: an accent-coloured text action ("done", "cancel").
struct TextButton: View {
  let title: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title).font(Type.textButton).foregroundStyle(Theme.accent)
        .padding(.horizontal, 12).frame(minHeight: 44)
    }
    .buttonStyle(.raven)
  }
}

/// `.knowledge-files.is-full .knowledge-icon`: 44pt, muted glyph; pressed =
/// text colour on the hover fill.
struct IconButton: View {
  let icon: String
  var pressed = false
  var disabled = false
  let label: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      LucideIcon(name: icon, size: 17)
        .foregroundStyle(pressed ? Theme.text : Theme.muted)
        .frame(width: 44, height: 44)
        .background(RoundedRectangle(cornerRadius: Theme.radiusIcon).fill(pressed ? Theme.hover : Color.clear))
    }
    .buttonStyle(.raven)
    .ravenDisabled(disabled, opacity: 0.3)
    .accessibilityLabel(label)
    .accessibilityAddTraits(pressed ? .isSelected : [])
  }
}


/// `.mobile-row`: a full-width sheet row (title, optional `small` line), a
/// hairline above every row but the first.
struct SheetRow<Trailing: View>: View {
  let title: String
  var detail: String?
  var destructive = false
  var primary = false
  var disabled = false
  var first = false
  let action: () -> Void
  @ViewBuilder var trailing: Trailing

  init(_ title: String, detail: String? = nil, destructive: Bool = false, primary: Bool = false, disabled: Bool = false, first: Bool = false, action: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
    self.title = title
    self.detail = detail
    self.destructive = destructive
    self.primary = primary
    self.disabled = disabled
    self.first = first
    self.action = action
    self.trailing = trailing()
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title)
            .font(primary ? Font.system(size: 16, weight: .semibold) : Type.row)
            .foregroundStyle(destructive ? Theme.destructive : primary ? Theme.accent : Theme.text)
          if let detail {
            Text(detail).font(Type.rowSmall).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        trailing
      }
      .multilineTextAlignment(.leading)
      .padding(.horizontal, 20).padding(.vertical, 13)
      .frame(minHeight: 48)
      .overlay(alignment: .top) { if !first { Rectangle().fill(Theme.border).frame(height: 1) } }
    }
    .buttonStyle(.raven)
    .ravenDisabled(disabled, opacity: 0.35)
  }
}


/// `.mobile-spinner`: a 16pt ring.
struct Spinner: View {
  @State private var turning = false

  var body: some View {
    Circle()
      .trim(from: 0.25, to: 1)
      .stroke(Theme.grab, style: StrokeStyle(lineWidth: 2, lineCap: .butt))
      .overlay(Circle().trim(from: 0, to: 0.25).stroke(Theme.text, lineWidth: 2))
      .frame(width: 16, height: 16)
      .rotationEffect(.degrees(turning ? 360 : 0))
      .onAppear { withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { turning = true } }
      .accessibilityHidden(true)
  }
}

// MARK: - Sheets

/// `.mobile-backdrop` + `.mobile-sheet`: a bottom sheet with a grab handle,
/// a title (and optional message) and "done". The content scrolls.
struct BottomSheet<Content: View>: View {
  let title: String
  var message: String?
  var doneTitle = "done"
  let onClose: () -> Void
  @ViewBuilder var content: Content

  init(title: String, message: String? = nil, doneTitle: String = "done", onClose: @escaping () -> Void, @ViewBuilder content: () -> Content) {
    self.title = title
    self.message = message
    self.doneTitle = doneTitle
    self.onClose = onClose
    self.content = content()
  }

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .bottom) {
        // Tap-outside-to-close only; the dim itself is `RavenSheetModifier`'s,
        // which fades in place instead of sliding with the sheet.
        Color.black.opacity(0.001).ignoresSafeArea()
          .contentShape(Rectangle())
          .onTapGesture(perform: onClose)
          .accessibilityHidden(true)
        VStack(spacing: 0) {
          RoundedRectangle(cornerRadius: 3).fill(Theme.grab).frame(width: 36, height: 5).padding(.top, 8)
          HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
              Text(title).font(Type.sheetTitle).foregroundStyle(Theme.text).frame(minHeight: 44)
                .accessibilityAddTraits(.isHeader)
              if let message {
                Text(message).font(Type.sheetMessage).foregroundStyle(Theme.muted).padding(.top, -8).padding(.bottom, 8)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            TextButton(title: doneTitle, action: onClose)
          }
          .padding(.leading, 20).padding(.trailing, 4).padding(.vertical, 4)
          ScrollView { VStack(spacing: 0) { content }.padding(.bottom, 8) }
            .fixedSize(horizontal: false, vertical: true)
        }
        // The sheet rides on the keyboard (`.mobile-backdrop` pads its bottom
        // by --keyboard-inset); under the keys the home-indicator inset is covered.
        .padding(.bottom, keyboard > 0 ? 0 : geo.safeAreaInsets.bottom)
        .frame(maxWidth: .infinity)
        .frame(maxHeight: (geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom - keyboard) * 0.85, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.panel, in: UnevenRoundedRectangle(topLeadingRadius: Theme.radiusSheet, topTrailingRadius: Theme.radiusSheet))
        .padding(.bottom, keyboard)
        .ignoresSafeArea(edges: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("sheet")
      }
      .ignoresSafeArea()
    }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
      guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
      let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
      let height = max(0, UIScreen.main.bounds.height - frame.minY)
      // The keyboard's own slide: the sheet moves with it, not after it.
      withAnimation(.timingCurve(0.38, 0.7, 0.125, 1, duration: max(duration, 0.01))) { keyboard = height }
    }
  }

  @State private var keyboard: CGFloat = 0
}

/// One option of an action sheet (ActionSheet.svelte / actionSheet.choose()).
struct SheetOption: Identifiable {
  let id = UUID()
  let text: String
  var detail: String?
  var destructive = false
  var disabled = false
  let action: () -> Void
}

/// A request for the app's one action sheet: row actions, the template
/// pickers, destructive confirmations (title + message + "delete").
struct ActionSheetRequest: Identifiable {
  let id = UUID()
  let title: String
  var message: String?
  let options: [SheetOption]

  static func confirmDestructive(_ title: String, _ message: String, _ confirm: String, action: @escaping () -> Void) -> ActionSheetRequest {
    ActionSheetRequest(title: title, message: message, options: [SheetOption(text: confirm, destructive: true, action: action)])
  }
}

/// Slides a bottom sheet up over the view (the same ease as the screen stack)
/// over a light flat dim (`Theme.backdrop`) that only fades — no blur, no
/// material, nothing sliding across the content behind.
struct RavenSheetModifier<Sheet: View>: ViewModifier {
  let presented: Bool
  @ViewBuilder let sheet: () -> Sheet

  func body(content: Content) -> some View {
    content.overlay {
      ZStack {
        if presented {
          Theme.backdrop.ignoresSafeArea()
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityHidden(true)
            .accessibilityIdentifier("sheet-backdrop")
          sheet()
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 120)), removal: .opacity.combined(with: .offset(y: 120))))
            .zIndex(1)
        }
      }
      .animation(.timingCurve(0.32, 0.72, 0, 1, duration: 0.28), value: presented)
    }
  }
}

extension View {
  func ravenSheet<Sheet: View>(presented: Bool, @ViewBuilder sheet: @escaping () -> Sheet) -> some View {
    modifier(RavenSheetModifier(presented: presented, sheet: sheet))
  }

  /// Hosts `ActionSheetRequest`s as the raven action sheet.
  func ravenActionSheet(_ request: Binding<ActionSheetRequest?>) -> some View {
    ravenSheet(presented: request.wrappedValue != nil) {
      if let current = request.wrappedValue {
        BottomSheet(title: current.title, message: current.message, doneTitle: current.message == nil ? "done" : "cancel", onClose: { request.wrappedValue = nil }) {
          ForEach(Array(current.options.enumerated()), id: \.element.id) { index, option in
            SheetRow(option.text, detail: option.detail, destructive: option.destructive, disabled: option.disabled, first: index == 0) {
              request.wrappedValue = nil
              option.action()
            }
          }
        }
      }
    }
  }
}

// MARK: - Anchored menu

/// One entry of the row menu (RowActions / MenuItem).
struct MenuEntry: Identifiable {
  let id = UUID()
  let label: String
  var icon: String?
  var destructive = false
  var separatorBefore = false
  var checked = false
  var disabled = false
  var identifier: String?
  let action: () -> Void
}

/// The context menu of direction D (`.menu` in the prototype): a rounded panel anchored to the row or button that
/// opened it, 42pt items, destructive in red.
struct AnchoredMenu: View {
  let entries: [MenuEntry]
  let anchor: CGRect
  let onClose: () -> Void

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .topLeading) {
        Color.black.opacity(0.001).ignoresSafeArea().contentShape(Rectangle()).onTapGesture(perform: onClose)
        let width: CGFloat = min(230, geo.size.width - 16)
        let height = entries.reduce(CGFloat(12)) { $0 + 42 + ($1.separatorBefore ? 9 : 0) }
        // No measured anchor (a row whose frame was never reported): centre the
        // menu rather than pinning it to the top-left corner / off screen.
        let anchor = anchor == .zero ? CGRect(x: (geo.size.width + width) / 2, y: geo.size.height / 3, width: 0, height: 0) : anchor
        let x = min(max(8, anchor.maxX - width), geo.size.width - width - 8)
        let below = anchor.maxY + 4
        let y = below + height > geo.size.height - 8 ? max(8, anchor.minY - 4 - height) : below
        VStack(spacing: 0) {
          ForEach(entries) { entry in
            if entry.separatorBefore { Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 8) }
            Button {
              onClose()
              entry.action()
            } label: {
              HStack(spacing: 14) {
                if let icon = entry.icon { LucideIcon(name: icon, size: 18).foregroundStyle(entry.destructive ? Theme.destructive : Theme.icon) } else { Color.clear.frame(width: 18, height: 18) }
                Text(entry.label)
                if entry.checked { Spacer(); LucideIcon(name: "check", size: 15) }
              }
              .font(Type.menuItem)
              .foregroundStyle(entry.destructive ? Theme.destructive : Theme.strong)
              .padding(.horizontal, 14)
              .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
              .contentShape(Rectangle())
            }
            .buttonStyle(.raven)
            .ravenDisabled(entry.disabled, opacity: 0.35)
            .accessibilityAddTraits(entry.checked ? .isSelected : [])
            .accessibilityIdentifier(entry.identifier ?? "menu-item")
          }
        }
        .padding(6)
        .frame(width: width)
        .background(Color(hex: "#242424").opacity(0.97), in: RoundedRectangle(cornerRadius: Theme.radiusMenu))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusMenu).strokeBorder(Color(hex: "#333333")))
        .shadow(color: Theme.shadow, radius: 20, y: 12)
        .offset(x: x, y: y)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menu")
      }
    }
  }
}

/// Reports a view's frame in a named coordinate space (for menu anchors).
struct FrameKey: PreferenceKey {
  static var defaultValue: [String: CGRect] = [:]
  static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue(), uniquingKeysWith: { $1 }) }
}

extension View {
  func reportFrame(_ id: String, in space: String) -> some View {
    background(GeometryReader { geo in Color.clear.preference(key: FrameKey.self, value: [id: geo.frame(in: .named(space))]) })
  }
}

struct RotatingIcon: View {
  let name: String
  @State private var turning = false
  var body: some View {
    LucideIcon(name: name, size: 14)
      .rotationEffect(.degrees(turning ? 360 : 0))
      .onAppear { withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { turning = true } }
  }
}

/// `.knowledge-sync-bar`: a thin accent bar (the list footer's top edge, the
/// first-run screen). With a `ratio` it fills that far; without one it sweeps
/// (`.is-indeterminate`).
struct SyncBar: View {
  var ratio: Double?
  var height: CGFloat = 2
  var track = Theme.accent.opacity(0.2)
  @State private var sweep = false

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .leading) {
        track
        if let ratio {
          Theme.accent.frame(width: geo.size.width * ratio)
            .animation(.easeOut(duration: 0.2), value: ratio)
        } else {
          Theme.accent.frame(width: geo.size.width * 0.35)
            .offset(x: sweep ? geo.size.width : -geo.size.width * 0.35)
            .onAppear { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { sweep = true } }
        }
      }
    }
    .frame(height: height)
    .clipped()
    .accessibilityHidden(true)
  }
}

/// SyncStatus.svelte: `.knowledge-sync` in the list footer. Cloud / cloud-off
/// / spinning refresh and what is going on in words: "syncing… 24/126" while
/// a delta lands, "synced · 2m ago" afterwards. Tapping syncs now.
///
/// Every autosave runs the status through pending → pushing → idle within a
/// couple of seconds; shown raw, the pill would flip three labels per save. A
/// transient state only shows once it has lasted a moment; a settled one
/// (idle, error) shows at once.
struct SyncPill: View {
  let sync: SyncSnapshot
  var identifier = "sync-pill"
  /// A short word for the header ("synced"); the full label stays the accessibility value.
  var compact = false
  let action: () -> Void
  @State private var shown = SyncSnapshot.Status.idle
  @State private var now = Date()
  @State private var pulse = false
  private let clock = Timer.publish(every: 30, on: .main, in: .common).autoconnect()
  static let transient: Duration = .milliseconds(500)

  private var busy: Bool { shown == .pulling || shown == .pushing }

  static func label(shown: SyncSnapshot.Status, sync: SyncSnapshot, now: Date) -> String {
    switch shown {
    case .pulling, .pushing:
      if let progress = sync.progress, progress.total > 0 { return "syncing… \(progress.done)/\(progress.total)" }
      return "syncing…"
    // A rejected api token is a settings problem, not a connectivity one: retrying alone won't fix it.
    case .error:
      switch sync.errorKind {
      case .token: return "api token rejected · check settings"
      case .unreachable: return "saved locally · " + ApiAuth.unreachableMessage
      case .other, nil: return "saved locally · retry sync"
      }
    case .pending: return "waiting to sync"
    case .idle:
      guard let at = sync.lastSyncedAt else { return "synced" }
      return "synced · " + ago(at, now)
    }
  }

  /// The header's one word.
  static func shortLabel(shown: SyncSnapshot.Status, sync: SyncSnapshot) -> String {
    switch shown {
    case .pulling, .pushing: return "syncing…"
    case .error:
      switch sync.errorKind {
      case .token: return "token rejected"
      case .unreachable: return "can't reach server"
      case .other, nil: return "saved locally"
      }
    case .pending: return "waiting to sync"
    case .idle: return "synced"
    }
  }

  static func ago(_ date: Date, _ now: Date) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(date).rounded()))
    if seconds < 60 { return "just now" }
    let minutes = Int((Double(seconds) / 60).rounded())
    if minutes < 60 { return "\(minutes)m ago" }
    let hours = Int((Double(minutes) / 60).rounded())
    return hours < 24 ? "\(hours)h ago" : "\(Int((Double(hours) / 24).rounded()))d ago"
  }

  /// The dot: white when the notes are on the server, an outline while they are only here, red when the sync failed.
  private var dot: some View {
    Group {
      switch shown {
      case .idle: Circle().fill(Theme.strong)
      case .error: Circle().fill(Theme.destructive)
      case .pending: Circle().strokeBorder(Theme.muted, lineWidth: 1.5)
      case .pulling, .pushing: Circle().fill(Theme.strong).opacity(pulse ? 0.25 : 1)
      }
    }
    .frame(width: 7, height: 7)
  }

  var body: some View {
    let label = Self.label(shown: shown, sync: sync, now: now)
    Button(action: action) {
      HStack(spacing: 7) {
        dot
        Text(compact ? Self.shortLabel(shown: shown, sync: sync) : label).font(compact ? Font.system(size: 11) : Type.sync).lineLimit(1)
      }
      .foregroundStyle(Theme.muted)
      .frame(minHeight: compact ? 16 : 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.raven)
    .disabled(busy)
    .accessibilityLabel(busy ? "syncing notes" : "sync now")
    .accessibilityValue(label)
    .accessibilityIdentifier(identifier)
    .onReceive(clock) { now = $0 }
    .task(id: sync.status) {
      let next = sync.status
      if next == .idle || next == .error { shown = next; now = Date(); return }
      try? await Task.sleep(for: Self.transient)
      if !Task.isCancelled { shown = next }
    }
    .onChange(of: busy) { _, isBusy in
      if isBusy { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { pulse = true } } else { withAnimation(.default) { pulse = false } }
    }
  }
}
