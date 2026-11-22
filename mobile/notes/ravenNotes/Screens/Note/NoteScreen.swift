import SwiftUI

/// How a note is opened (nav.svelte.ts `openNote`).
struct NoteRoute: Hashable {
  let id: String
  /// What a fresh open starts in: reading for a list tap, editing for a new note.
  var mode: EditorMode?
  /// Put the caret at the end of the body and raise the keyboard (a new note).
  var focusBody = false
  /// Scroll to this offset (a search hit, a heading link).
  var offset: Int?
}

/// One note on the phone (NoteScreen.svelte): back to the list, the native
/// editor (live-styled Markdown, with a reading-view toggle), the formatting
/// bar while editing, and one actions sheet: find, bookmark, publish, open
/// the web page, delete.
struct NoteScreen: View {
  @EnvironmentObject private var app: AppModel
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  let route: NoteRoute
  let onNavigate: (NoteRoute) -> Void
  /// Decided once, when the screen opens: a note trashed from its own actions
  /// sheet keeps its editor on screen while the screen slides away.
  @State private var missing: Bool?

  var body: some View {
    Group {
      if missing ?? (app.note(route.id) == nil) {
        VStack(spacing: 16) {
          Text("this note is in trash or is unavailable.").font(Type.empty).foregroundStyle(Theme.muted)
          TextButton(title: "back to notes") { dismiss() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.panel)
      } else {
        NoteBody(model: NoteScreenModel(id: route.id, app: app, initialMode: route.mode, focusBody: route.focusBody, offset: route.offset), onNavigate: onNavigate)
      }
    }
    .onAppear { if missing == nil { missing = app.note(route.id) == nil } }
  }
}

private struct NoteBody: View {
  @EnvironmentObject private var app: AppModel
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var model: NoteScreenModel
  let onNavigate: (NoteRoute) -> Void
  @State private var menu = false
  @State private var actionSheet: ActionSheetRequest?

  init(model: @autoclosure @escaping () -> NoteScreenModel, onNavigate: @escaping (NoteRoute) -> Void) {
    _model = StateObject(wrappedValue: model())
    self.onNavigate = onNavigate
  }

  private var note: Note? { app.note(model.id) }

  var body: some View {
    VStack(spacing: 0) {
      header
      if let error = model.error {
        Button { model.flush() } label: {
          Text(error).font(Type.error).foregroundStyle(Theme.errorText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .buttonStyle(.raven)
        .accessibilityIdentifier("note-error")
      }
      NoteEditor(controller: model.editor)
        .opacity(model.swapping ? 0 : 1)
        .animation(.easeOut(duration: 0.12), value: model.swapping)
    }
    .background(Theme.bg)
    .ravenSheet(presented: menu) { actions }
    .ravenActionSheet($actionSheet)
    .onAppear {
      model.onNavigate = { id, offset in onNavigate(NoteRoute(id: id, offset: offset)) }
    }
    .onDisappear {
      // Leaving saves; the pop itself never waits for it.
      model.flush()
      model.savePosition()
    }
    .onChange(of: note) { _, next in model.noteChanged(next) }
    .onChange(of: app.notes.map(\.title)) { _, _ in model.refreshLinks() }
    .onChange(of: scenePhase) { _, phase in
      // Leaving the app ends editing and saves.
      if phase != .active {
        model.editor.dismissKeyboard()
        model.flush()
      }
    }
  }

  // MARK: Header (`.mobile-header`)

  private var header: some View {
    HStack(spacing: 0) {
      Button { back() } label: {
        HStack(spacing: 2) {
          LucideIcon(name: "chevron-left", size: 20)
          Text("notes")
        }
        .font(Type.textButton).foregroundStyle(Theme.accent)
        .padding(.horizontal, 12).frame(minHeight: 44)
      }
      .buttonStyle(.raven)
      .accessibilityLabel("back to notes")
      .accessibilityIdentifier("back-button")

      // The title only appears here once the note's own title has scrolled
      // under the header.
      Text(note?.title ?? "")
        .font(Type.headerTitle).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
        .opacity(model.titleHidden ? 1 : 0)
        .animation(.easeOut(duration: 0.16), value: model.titleHidden)
        .accessibilityHidden(!model.titleHidden)

      if model.editing {
        Button { model.editor.dismissKeyboard() } label: {
          Text("done").font(Type.textButton).foregroundStyle(Theme.accent).padding(.horizontal, 12).frame(minHeight: 44)
        }
        .buttonStyle(.raven)
        .accessibilityLabel("dismiss keyboard")
        .accessibilityIdentifier("done-button")
      } else {
        headerIcon(model.mode == .read ? "pencil" : "book-open", size: 20, label: model.mode == .read ? "edit note" : "reading view") { model.toggleMode() }
          .accessibilityIdentifier("mode-button")
      }
      headerIcon("ellipsis", size: 21, label: "note actions") {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        model.editor.dismissKeyboard()
        menu = true
      }
      .accessibilityIdentifier("note-actions-button")
    }
    .frame(minHeight: 48)
    .padding(.horizontal, 4)
    .background(Theme.bg)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
  }

  /// `.mobile-icon`: 44pt, #c4c4c4.
  private func headerIcon(_ icon: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      LucideIcon(name: icon, size: size).foregroundStyle(Theme.icon).frame(width: 44, height: 44)
    }
    .buttonStyle(.raven)
    .accessibilityLabel(label)
  }

  private func back() {
    model.flush()
    dismiss()
  }

  // MARK: Actions sheet

  @ViewBuilder
  private var actions: some View {
    if let note {
      BottomSheet(title: "note actions", onClose: { menu = false }) {
        SheetRow("find in note", first: true) {
          menu = false
          model.editor.find()
        }
        SheetRow(note.isBookmarked ? "remove bookmark" : "bookmark") {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          app.setBookmarked(note.id, !note.isBookmarked)
          menu = false
        }
        .accessibilityIdentifier("action-bookmark")
        SheetRow(note.isPublic ? "make private" : "make public") {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          app.setPublic(note.id, !note.isPublic)
          menu = false
        }
        .accessibilityIdentifier("action-public")
        // A greyed-out row says why it is greyed out; a bare one reads as broken.
        SheetRow("open in browser", detail: note.isPublic ? nil : "make the note public first", disabled: !note.isPublic) {
          menu = false
          if let url = app.shareUrl(note.id) { UIApplication.shared.open(url) }
        }
        .accessibilityIdentifier("action-open")
        SheetRow("delete", destructive: true) {
          menu = false
          UINotificationFeedbackGenerator().notificationOccurred(.warning)
          actionSheet = .confirmDestructive("delete this note?", "it moves to trash; restore it from the notes list.", "delete") {
            model.flush()
            app.moveToTrash(note.id)
            dismiss()
          }
        }
        .accessibilityIdentifier("action-delete")
      }
    }
  }
}

/// Hosts the UIKit editor. The controller owns the view; SwiftUI only places it.
struct NoteEditor: UIViewRepresentable {
  let controller: NoteEditorController

  func makeUIView(context: Context) -> NoteTextView { controller.textView }
  func updateUIView(_ view: NoteTextView, context: Context) {}
}
