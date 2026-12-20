import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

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

/// The editor of the open note (direction D: it fills the screen): a thin header (library, search, new, menu), the native
/// editor, and the format pill floating over its bottom edge while it is being edited. Everything that is not the
/// note, the library, the palette and settings, is a layer of `EditorShell` over this.
struct NoteScreen: View {
  @EnvironmentObject private var app: AppModel
  let route: NoteRoute

  var body: some View {
    if app.note(route.id) == nil {
      Theme.bg.accessibilityIdentifier("note-unavailable")
    } else {
      NoteBody(model: NoteScreenModel(id: route.id, app: app, initialMode: route.mode, focusBody: route.focusBody, offset: route.offset))
    }
  }
}

private struct NoteBody: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var shell: ShellModel
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.horizontalSizeClass) private var sizeClass
  @StateObject private var model: NoteScreenModel
  @State private var menu: CGRect?
  /// The "attach" sheet, then the system picker it opens.
  @State private var attach = false
  @State private var photoPicker = false
  @State private var filePicker = false
  @State private var photos: [PhotosPickerItem] = []
  @State private var frames: [String: CGRect] = [:]

  init(model: @autoclosure @escaping () -> NoteScreenModel) {
    _model = StateObject(wrappedValue: model())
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
        .overlay(alignment: .bottom) { pill }
    }
    .background(Theme.bg)
    // A layer over the editor is modal: nothing of the note behind it is reachable.
    .accessibilityHidden(shell.overlayOpen)
    .coordinateSpace(name: "note")
    .onPreferenceChange(FrameKey.self) { frames = $0 }
    .overlay { if let anchor = menu { AnchoredMenu(entries: entries, anchor: anchor) { menu = nil } } }
    .ravenSheet(presented: attach) { attachSheet }
    .photosPicker(isPresented: $photoPicker, selection: $photos, matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible)
    .onChange(of: photos) { _, picked in
      guard !picked.isEmpty else { return }
      photos = []
      Task { await importPhotos(picked) }
    }
    .fileImporter(isPresented: $filePicker, allowedContentTypes: [.image, .movie, .pdf], allowsMultipleSelection: true) { result in
      if case .success(let urls) = result { importDocuments(urls) }
    }
    .onAppear {
      shell.activeNote = model
      model.onNavigate = { id, offset in shell.open(id: id, offset: offset) }
      model.onOpenFile = { shell.file = FileRoute(id: $0) }
      model.onAttach = {
        model.editor.dismissKeyboard()
        attach = true
      }
    }
    .onDisappear {
      // Leaving saves; the switch itself never waits for it.
      model.flush()
      model.savePosition()
      if shell.activeNote === model { shell.activeNote = nil }
    }
    .onChange(of: note) { _, next in model.noteChanged(next) }
    .onChange(of: app.notes.map(\.title)) { _, _ in model.refreshLinks() }
    // A file's row can arrive after the note that embeds it.
    .onChange(of: app.files.map(\.id)) { _, _ in model.refreshEmbeds() }
    .onChange(of: scenePhase) { _, phase in
      // Leaving the app ends editing and saves.
      if phase != .active {
        model.editor.dismissKeyboard()
        model.flush()
      }
    }
  }

  // MARK: The pill

  @ViewBuilder
  private var pill: some View {
    if model.pillVisible && !shell.overlayOpen {
      FormatPill(state: model.formatState, compactWidth: sizeClass != .regular, run: { model.editor.run($0) }, attach: { model.onAttach() }, dismiss: { model.editor.dismissKeyboard() })
        .padding(.bottom, 12)
        .transition(.opacity.combined(with: .offset(y: 16)))
    }
  }

  // MARK: Header (`.dnav`)

  private var header: some View {
    HStack(spacing: 0) {
      if shell.canGoBack {
        NavIconButton(icon: "chevron-left", label: "back", size: 22) { back() }
          .accessibilityIdentifier("back-button")
      }
      NavIconButton(icon: "layout-grid", label: "open library", size: 21) { shell.openLibrary() }
        .accessibilityIdentifier("library-button")
      VStack(spacing: 2) {
        Text(note?.title ?? "").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.strong).lineLimit(1).truncationMode(.tail)
          .accessibilityIdentifier("header-title")
        SyncPill(sync: app.sync, compact: true) { Task { await app.syncNow() } }
      }
      .frame(maxWidth: .infinity)
      NavIconButton(icon: "search", label: "search", size: 21) { shell.openPalette() }
        .accessibilityIdentifier("palette-button")
      if sizeClass == .regular {
        NavIconButton(icon: model.mode == .read ? "pencil" : "eye", label: model.mode == .read ? "edit note" : "reading view", size: 21) { model.toggleMode() }
          .accessibilityIdentifier("mode-button")
      }
      RoundButton(icon: "plus", label: "+ new", small: true) { shell.createNote() }
        .accessibilityIdentifier("new-note-button")
      NavIconButton(icon: "ellipsis", label: "note actions", size: 21) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        model.editor.dismissKeyboard()
        menu = frames["more"] ?? .zero
      }
      .reportFrame("more", in: "note")
      .accessibilityIdentifier("note-actions-button")
    }
    .frame(minHeight: 52)
    .padding(.horizontal, 4)
    .background(Theme.bg)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
  }

  private func back() {
    model.flush()
    shell.back()
  }

  // MARK: The note's menu

  private var entries: [MenuEntry] {
    guard let note else { return [] }
    let reading = model.mode == .read
    return [
      MenuEntry(label: "Find in note", icon: "search", identifier: "action-find") { model.editor.find() },
      MenuEntry(label: "Attach photo, video or file", icon: "paperclip", disabled: reading || model.attaching, identifier: "action-attach") { attach = true },
      MenuEntry(label: note.isBookmarked ? "Unpin" : "Pin", icon: "bookmark", identifier: "action-pin") { shell.togglePin(note.id) },
      MenuEntry(label: note.isPublic ? "Make private" : "Make public", icon: "globe", identifier: "action-public") { shell.togglePublic(note.id) },
      MenuEntry(label: "Open in browser", icon: "share", disabled: !note.isPublic, identifier: "action-open") {
        if let url = app.shareUrl(note.id) { UIApplication.shared.open(url) }
      },
      MenuEntry(label: "Export PDF", icon: "file-text", identifier: "action-export") { model.exportPdf() },
      MenuEntry(label: "Rename", icon: "pencil", identifier: "action-rename") { model.beginRename() },
      MenuEntry(label: reading ? "Edit" : "Reading view", icon: reading ? "pencil" : "eye", identifier: "action-mode") { model.toggleMode() },
      MenuEntry(label: "Move to trash", icon: "trash-2", destructive: true, separatorBefore: true, identifier: "action-delete") {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        model.flush()
        shell.trash(note.id)
      },
    ]
  }
}

// MARK: - Attaching (NoteScreen.svelte `attach` / `importFiles`)

extension NoteBody {
  /// The "attach" sheet: the system photo picker or Files.
  var attachSheet: some View {
    BottomSheet(title: "attach", onClose: { attach = false }) {
      SheetRow("photo or video", disabled: model.attaching, first: true) {
        attach = false
        photoPicker = true
      }
      .accessibilityIdentifier("attach-photo")
      SheetRow("file", disabled: model.attaching) {
        attach = false
        filePicker = true
      }
      .accessibilityIdentifier("attach-file")
    }
  }

  /// Photos come without a file name: name them by kind and type.
  func importPhotos(_ items: [PhotosPickerItem]) async {
    var picked: [NoteScreenModel.Picked] = [], failed: [String] = []
    for (index, item) in items.enumerated() {
      let type = item.supportedContentTypes.first
      let stem = (type?.conforms(to: .movie) ?? false) ? "video" : "photo"
      let name = "\(stem)\(items.count > 1 ? "-\(index + 1)" : "").\(type?.preferredFilenameExtension ?? "jpg")"
      if let bytes = try? await item.loadTransferable(type: Data.self) {
        picked.append(.init(name: name, mimeType: type?.preferredMIMEType ?? "", bytes: bytes))
      } else {
        failed.append(name)
      }
    }
    model.importFiles(picked, failed: failed)
  }

  /// Files hands out security-scoped URLs: read each while access is held.
  func importDocuments(_ urls: [URL]) {
    var picked: [NoteScreenModel.Picked] = [], failed: [String] = []
    for url in urls {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      if let bytes = try? Data(contentsOf: url) {
        picked.append(.init(name: url.lastPathComponent, mimeType: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "", bytes: bytes))
      } else {
        failed.append(url.lastPathComponent)
      }
    }
    model.importFiles(picked, failed: failed)
  }
}

/// Hosts the UIKit editor. The controller owns the view; SwiftUI only places it.
struct NoteEditor: UIViewRepresentable {
  let controller: NoteEditorController

  func makeUIView(context: Context) -> NoteTextView { controller.textView }
  func updateUIView(_ view: NoteTextView, context: Context) {}
}
