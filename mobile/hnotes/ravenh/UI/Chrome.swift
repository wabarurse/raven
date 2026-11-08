import SwiftUI

// The raven phone chrome (mobile/raven/src/mobile.css + mobile/raven/src/components) in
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

/// `.mobile-hnote-action`: a small text action in the notebook header/toolbar.
struct HnoteAction<Label: View>: View {
  let action: () -> Void
  @ViewBuilder var label: Label
  @Environment(\.horizontalSizeClass) private var sizeClass

  init(action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
    self.action = action
    self.label = label()
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) { label }
        .font(Type.action)
        .foregroundStyle(Theme.text)
        .lineLimit(1)
        .padding(.horizontal, sizeClass == .compact ? 8 : 10)
        .frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: Theme.radiusTool).fill(Color.clear))
    }
    .buttonStyle(.raven)
  }
}

extension HnoteAction where Label == Text {
  init(_ title: String, action: @escaping () -> Void) {
    self.init(action: action) { Text(title) }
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

/// `.mobile-tool`: 36×40 toolbar glyph; pressed = accent fill, dark glyph.
struct ToolButton<Content: View>: View {
  var pressed = false
  var disabled = false
  let label: String
  let action: () -> Void
  @ViewBuilder var content: Content

  init(pressed: Bool = false, disabled: Bool = false, label: String, action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
    self.pressed = pressed
    self.disabled = disabled
    self.label = label
    self.action = action
    self.content = content()
  }

  var body: some View {
    Button(action: action) {
      content
        .foregroundStyle(pressed ? Theme.onAccent : Theme.icon)
        .frame(width: 36, height: 40)
        .background(RoundedRectangle(cornerRadius: Theme.radiusTool).fill(pressed ? Theme.accent : Color.clear))
    }
    .buttonStyle(.raven)
    .ravenDisabled(disabled, opacity: 0.3)
    .accessibilityLabel(label)
    .accessibilityAddTraits(pressed ? .isSelected : [])
  }
}

/// `.mobile-pill-button`: the page manager's header buttons.
struct PillButton: View {
  let title: String
  var pressed = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title).font(Type.pill)
        .foregroundStyle(pressed ? Theme.onAccent : Theme.text)
        .padding(.horizontal, 12)
        .frame(minWidth: 60, minHeight: 36)
        .background(RoundedRectangle(cornerRadius: Theme.radiusTool).fill(pressed ? Theme.accent : Theme.hover))
    }
    .buttonStyle(.raven)
  }
}

/// `.mobile-chip`: the selection bar's actions.
struct Chip: View {
  let title: String
  var destructive = false
  var disabled = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title).font(Type.action).lineLimit(1)
        .foregroundStyle(destructive ? Theme.destructive : Theme.text)
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(RoundedRectangle(cornerRadius: Theme.radiusTool).fill(Theme.hover))
    }
    .buttonStyle(.raven)
    .ravenDisabled(disabled, opacity: 0.45)
  }
}

/// `.knowledge-button`: the settings screen's small grey button.
struct SettingsButton: View {
  let title: String
  var disabled = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title).font(Type.settingControl).foregroundStyle(Theme.text)
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 32)
        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.button))
    }
    .buttonStyle(.raven)
    .ravenDisabled(disabled, opacity: 0.5)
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

/// `.mobile-toggle`: the create sheet's switch (46×28, white knob).
struct RavenToggle: View {
  let on: Bool

  var body: some View {
    ZStack(alignment: on ? .trailing : .leading) {
      Capsule().fill(on ? Theme.accent : Theme.grab).frame(width: 46, height: 28)
      Circle().fill(.white).frame(width: 24, height: 24).padding(2)
    }
    .animation(.easeOut(duration: 0.16), value: on)
    .accessibilityHidden(true)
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
        .padding(.bottom, geo.safeAreaInsets.bottom)
        .frame(maxWidth: .infinity)
        .frame(maxHeight: geo.size.height * 0.85, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.panel, in: UnevenRoundedRectangle(topLeadingRadius: Theme.radiusSheet, topTrailingRadius: Theme.radiusSheet))
        .ignoresSafeArea(edges: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("sheet")
      }
      .ignoresSafeArea()
    }
  }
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
  let action: () -> Void
}

/// `.knowledge-context-menu` on the phone: a panel-coloured menu anchored to
/// the row (or icon) that opened it, 44pt items, destructive in red.
struct AnchoredMenu: View {
  let entries: [MenuEntry]
  let anchor: CGRect
  let onClose: () -> Void

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .topLeading) {
        Color.black.opacity(0.001).ignoresSafeArea().contentShape(Rectangle()).onTapGesture(perform: onClose)
        let width: CGFloat = 192
        let height = entries.reduce(CGFloat(8)) { $0 + 44 + ($1.separatorBefore ? 9 : 0) }
        // No measured anchor (a row whose frame was never reported): centre the
        // menu rather than pinning it to the top-left corner / off screen.
        let anchor = anchor == .zero ? CGRect(x: (geo.size.width + width) / 2, y: geo.size.height / 3, width: 0, height: 0) : anchor
        let x = min(max(8, anchor.maxX - width), geo.size.width - width - 8)
        let below = anchor.maxY + 4
        let y = below + height > geo.size.height - 8 ? max(8, anchor.minY - 4 - height) : below
        VStack(spacing: 0) {
          ForEach(entries) { entry in
            if entry.separatorBefore { Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 4) }
            Button {
              onClose()
              entry.action()
            } label: {
              HStack(spacing: 8) {
                if let icon = entry.icon { LucideIcon(name: icon, size: 16) }
                Text(entry.label)
                if entry.checked { Spacer(); LucideIcon(name: "check", size: 14) }
              }
              .font(Type.menuItem)
              .foregroundStyle(entry.destructive ? Theme.destructive : Theme.text)
              .padding(.horizontal, 10).padding(.vertical, 6)
              .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.raven)
            .accessibilityAddTraits(entry.checked ? .isSelected : [])
          }
        }
        .padding(4)
        .frame(width: width)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.radiusMenu))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusMenu).strokeBorder(Theme.border))
        .shadow(color: Theme.shadow, radius: 12, y: 8)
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

// MARK: - Sync status

/// HnoteSyncPill.svelte: `.knowledge-sync` in the list footer — cloud /
/// cloud-off / spinning refresh, the same wording as the notes app, a thin
/// accent bar along the top of the footer while a pass runs.
struct SyncStatusView: View {
  let status: SyncStatus
  var lastPushAt: String?
  let action: () -> Void
  @State private var now = Date()
  private let clock = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

  private var failed: Bool { status.lastError != nil }
  private var label: String {
    if status.syncing { return "syncing…" }
    if status.tokenRejected { return "api token rejected · check settings" }
    if failed { return "saved locally · retry sync" }
    if status.pendingChanges > 0 { return "waiting to sync" }
    if let at = lastPushAt, let date = Timestamps.date(at) { return "synced · " + ago(date) }
    return "synced"
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if status.syncing { RotatingIcon(name: "refresh-cw") } else { LucideIcon(name: failed ? "cloud-off" : "cloud", size: 14) }
        Text(label).font(Type.sync)
      }
      .foregroundStyle(Theme.muted)
      .frame(minHeight: 44)
    }
    .buttonStyle(.raven)
    .disabled(status.syncing)
    .accessibilityLabel(failed ? "retry handwritten sync" : "handwritten sync status")
    .accessibilityValue(label)
    .accessibilityIdentifier("sync-pill")
    .onReceive(clock) { now = $0 }
  }

  private func ago(_ date: Date) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(date).rounded()))
    if seconds < 60 { return "just now" }
    let minutes = Int((Double(seconds) / 60).rounded())
    if minutes < 60 { return "\(minutes)m ago" }
    let hours = Int((Double(minutes) / 60).rounded())
    return hours < 24 ? "\(hours)h ago" : "\(Int((Double(hours) / 24).rounded()))d ago"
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

/// `.knowledge-sync-bar.is-indeterminate`: a 2pt sweep along the footer's top edge.
struct SyncBar: View {
  @State private var sweep = false
  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .leading) {
        Theme.accent.opacity(0.2)
        Theme.accent.frame(width: geo.size.width * 0.35)
          .offset(x: sweep ? geo.size.width : -geo.size.width * 0.35)
      }
      .onAppear { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { sweep = true } }
    }
    .frame(height: 2)
    .clipped()
    .accessibilityHidden(true)
  }
}

// MARK: - Page thumbnails

/// `.mobile-page-image` template fills: white / near-black, with the grid
/// pattern drawn like the CSS gradients (8 rows, 6 columns).
struct TemplateBackground: View {
  let template: String?

  private var isDark: Bool { template == "dark" || template?.hasSuffix("-dark") == true }
  private var isGrid: Bool { template?.hasPrefix("grid") == true }
  private var isLined: Bool { template == "lined" }

  var body: some View {
    ZStack {
      (isDark ? Theme.pageDark : Theme.pageLight)
      if isGrid || isLined {
        Canvas { context, size in
          let line = isDark ? Theme.gridDark : Theme.gridLight
          for i in 1...8 {
            let y = size.height * CGFloat(i) / 8 - 0.5
            context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(line))
          }
          if isGrid {
            for i in 1...6 {
              let x = size.width * CGFloat(i) / 6 - 0.5
              context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(line))
            }
          }
        }
      }
    }
  }
}
