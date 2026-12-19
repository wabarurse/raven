import SwiftUI

/// The app's one screen (direction D, "editor first"): the open note fills it, and everything else is a layer over it, in
/// this order: the library that slides in from the left (an edge drag or the grid button), the search and command
/// palette (⌘K), settings, an attachment, a confirmation, and a toast. There is no navigation stack: going from note to
/// note is `ShellModel`'s history.
struct EditorShell: View {
  @EnvironmentObject private var app: AppModel
  @StateObject private var shell: ShellModel
  @StateObject private var list = NotesListModel()
  @Environment(\.horizontalSizeClass) private var sizeClass

  init(app: AppModel) {
    _shell = StateObject(wrappedValue: ShellModel(app: app))
  }

  var body: some View {
    ZStack {
      editor
      LibraryOverlay(list: list)
      palette
      settings
      toast
    }
    .background(Theme.bg.ignoresSafeArea())
    .environmentObject(shell)
    .ravenActionSheet($shell.actionSheet)
    .fullScreenCover(item: $shell.file) { route in
      FileScreen(route: route)
        .environmentObject(app)
        .environmentObject(shell)
        .preferredColorScheme(.dark)
    }
    .background { shortcuts }
    .onAppear { shell.showSomething() }
    .onChange(of: app.loaded) { _, _ in shell.showSomething() }
    .onChange(of: app.notes) { _, _ in shell.notesChanged() }
  }

  @ViewBuilder
  private var editor: some View {
    if let route = shell.route {
      NoteScreen(route: route)
        .id(route.id)
    } else {
      emptyEditor
    }
  }

  /// No notes at all (or still loading): a way to write the first one.
  private var emptyEditor: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        NavIconButton(icon: "layout-grid", label: "open library", size: 21) { shell.openLibrary() }
          .accessibilityIdentifier("library-button")
        Spacer()
        NavIconButton(icon: "search", label: "search", size: 21) { shell.openPalette() }
          .accessibilityIdentifier("palette-button")
        RoundButton(icon: "plus", label: "+ new", small: true) { shell.createNote() }
          .accessibilityIdentifier("new-note-button")
      }
      .frame(minHeight: 52).padding(.horizontal, 4)
      .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
      VStack(spacing: 10) {
        LucideIcon(name: "file-text", size: 34, strokeWidth: 1.2).foregroundStyle(Theme.muted)
        Text("No notes").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.strong)
        Text("Create one to start writing.").font(.system(size: 14)).foregroundStyle(Theme.muted)
        Button { shell.createNote() } label: {
          Text("New note").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 18).frame(height: 38).background(Capsule().fill(Theme.strong))
        }
        .buttonStyle(FlatPressStyle())
        .accessibilityIdentifier("empty-new-note")
      }
      .padding(.top, 120)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("empty-editor")
    }
    .background(Theme.bg)
    .accessibilityHidden(shell.overlayOpen)
  }

  // MARK: Layers

  @ViewBuilder
  private var palette: some View {
    if shell.paletteOpen {
      ZStack(alignment: .top) {
        Theme.backdrop.ignoresSafeArea()
          .contentShape(Rectangle())
          .onTapGesture { shell.paletteOpen = false }
          .accessibilityHidden(true)
        PaletteView()
          .frame(maxWidth: sizeClass == .regular ? 640 : 361)
          .padding(.horizontal, 16)
          .padding(.top, sizeClass == .regular ? 60 : 8)
      }
      .transition(.opacity)
      .zIndex(2)
    }
  }

  @ViewBuilder
  private var settings: some View {
    let regular = sizeClass == .regular
    ZStack(alignment: regular ? .trailing : .bottom) {
      if shell.settingsOpen {
        Theme.backdrop.ignoresSafeArea()
          .contentShape(Rectangle())
          .onTapGesture { shell.settingsOpen = false }
          .transition(.opacity)
          .accessibilityHidden(true)
        SettingsSheet(list: list) { shell.settingsOpen = false }
          .frame(maxWidth: regular ? 520 : .infinity, maxHeight: .infinity)
          .background(Theme.bg.ignoresSafeArea(edges: .vertical))
          .clipShape(UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: regular ? 0 : 0, bottomTrailingRadius: 0, topTrailingRadius: regular ? 0 : 16))
          .overlay(alignment: regular ? .leading : .top) {
            if regular { Rectangle().fill(Theme.border).frame(width: 1).ignoresSafeArea() } else { Rectangle().fill(Theme.border).frame(height: 1) }
          }
          .padding(.top, regular ? 0 : 12)
          .transition(.move(edge: regular ? .trailing : .bottom))
          .zIndex(1)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.28), value: shell.settingsOpen)
    .zIndex(3)
  }

  @ViewBuilder
  private var toast: some View {
    VStack {
      Spacer()
      if let toast = shell.toast {
        ToastView(toast: toast) {
          shell.dismissToast()
          toast.action?()
        }
        .padding(.bottom, 86)
        .transition(.opacity.combined(with: .offset(y: 12)))
      }
    }
    .animation(.easeOut(duration: 0.2), value: shell.toast)
    .allowsHitTesting(shell.toast != nil)
  }

  /// ⌘K opens the palette, ⌘N a new note.
  private var shortcuts: some View {
    ZStack {
      Button("search and commands") { if shell.paletteOpen { shell.paletteOpen = false } else { shell.openPalette() } }
        .keyboardShortcut("k", modifiers: .command)
      Button("new note") { shell.createNote() }
        .keyboardShortcut("n", modifiers: .command)
    }
    .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
  }
}

extension FileRoute: Identifiable {}
