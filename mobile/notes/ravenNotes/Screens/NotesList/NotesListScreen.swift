import SwiftUI

/// The Notes screen of the raven phone app (NotesTab.svelte + NotesList.svelte
/// `layout="full"`): one header row ("notes", the files / bookmarks places,
/// then trash, + new and sort), flat rows (bookmark flag, title, modified
/// date), and the "raven" footer with settings and the sync pill. A long
/// press or a short swipe left on a row opens bookmark / move to trash; pull
/// down to sync now. The trash lists what was deleted, with restore and
/// delete forever on each row.
/// State and ordering live in `NotesListModel`; this view lays out and forwards.
struct NotesListScreen: View {
  @EnvironmentObject private var app: AppModel
  @ObservedObject var list: NotesListModel
  let onOpen: (NoteRoute) -> Void
  let onOpenFile: (FileRoute) -> Void
  let onSettings: () -> Void

  @State private var actionSheet: ActionSheetRequest?
  @State private var menu: (entries: [MenuEntry], anchor: CGRect)?
  /// The row whose swipe already opened the menu (one menu per swipe).
  @State private var swiping: String?
  @State private var frames: [String: CGRect] = [:]

  private var section: ListSection { list.section }
  private var rows: [NoteRow] { list.rows(notes: app.notes, trashed: app.trashed) { app.noteIndex } }
  @FocusState private var searching: Bool

  var body: some View {
    VStack(spacing: 0) {
      header
      if section == .search { searchField }
      if section == .bookmarks || section == .trash {
        Text(section.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 16).padding(.bottom, 12)
      }
      scroll
      footer
    }
    .background(Theme.panel)
    .coordinateSpace(name: "screen")
    .onPreferenceChange(FrameKey.self) { frames = $0 }
    .overlay { if let menu { AnchoredMenu(entries: menu.entries, anchor: menu.anchor) { self.menu = nil } } }
    .ravenActionSheet($actionSheet)
  }

  // MARK: Header (`.knowledge-file-tabs.is-full`)

  private var header: some View {
    HStack(spacing: 2) {
      Text(section.title)
        .font(Type.paneTitle).foregroundStyle(Theme.text).lineLimit(1)
        .padding(.leading, 8)
        .accessibilityIdentifier("pane-title")
        .accessibilityAddTraits(.isHeader)
      if section == .trash {
        IconButton(icon: "arrow-left", label: "back to files") { list.section = .files }
      } else {
        IconButton(icon: "files", pressed: section == .files, label: "files") { list.section = .files }
        IconButton(icon: "search", pressed: section == .search, label: "search notes") {
          list.section = .search
          // The search place opens ready to type.
          searching = true
        }
        .accessibilityIdentifier("search-tab")
        IconButton(icon: "bookmark", pressed: section == .bookmarks, label: "bookmarks") { list.section = .bookmarks }
      }
      Spacer(minLength: 8)
      if section == .files {
        IconButton(icon: "trash-2", label: "trash (\(app.trashed.count))") { list.section = .trash }
          .accessibilityIdentifier("trash-button")
        IconButton(icon: "file-plus-2", label: "+ new") { create() }
          .accessibilityIdentifier("new-note-button")
        IconButton(icon: "arrow-down-a-z", label: "change sort order") {
          menu = (NoteSort.allCases.map { option in
            MenuEntry(label: option.label, checked: option == list.sort) { list.sort = option }
          }, frames["sort"] ?? .zero)
        }
        .reportFrame("sort", in: "screen")
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 4)
  }

  // MARK: Search (`.knowledge-search`, is-full)

  private var searchField: some View {
    HStack(spacing: 6) {
      LucideIcon(name: "search", size: 15).foregroundStyle(Theme.muted)
      TextField("", text: $list.query, prompt: Text("search notes").foregroundStyle(Theme.muted))
        .font(Type.row).foregroundStyle(Theme.text).tint(Theme.accent)
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .submitLabel(.search)
        .focused($searching)
        .onSubmit { searching = false }
        .padding(.vertical, 10)
        .accessibilityLabel("search notes")
        .accessibilityIdentifier("search-field")
      if !list.query.isEmpty {
        Button {
          list.query = ""
          searching = true
        } label: {
          LucideIcon(name: "x", size: 15).foregroundStyle(Theme.muted).frame(width: 28, height: 28)
        }
        .buttonStyle(.raven)
        .accessibilityLabel("clear search")
        .accessibilityIdentifier("search-clear")
      }
    }
    .padding(.leading, 10).padding(.trailing, 4)
    .overlay { RoundedRectangle(cornerRadius: 6).stroke(Theme.border, lineWidth: 1) }
    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 12)
  }

  /// The excerpt under a search hit, the matched words on `.knowledge-file-name mark`.
  private func excerpt(_ text: String) -> Text {
    NotesListModel.highlight(text, term: list.query).reduce(Text("")) { line, part in
      var piece = AttributedString(part.text)
      if part.match {
        piece.backgroundColor = Theme.mark
        piece.foregroundColor = Theme.text
      }
      return line + Text(piece)
    }
  }

  // MARK: Attachments (AttachmentCatalog.svelte)

  /// The images, videos and PDFs imported into notes: a section under the
  /// notes that folds (and remembers). A row opens the file; a long press
  /// offers rename and save original. While searching, it lists the files
  /// whose name matches and disappears when none does.
  @ViewBuilder
  private var catalog: some View {
    let query = section == .search ? list.query : ""
    let visible = NotesListModel.attachments(app.files, query: query)
    if query.isEmpty || !visible.isEmpty {
      VStack(spacing: 1) {
        Button { list.attachmentsCollapsed.toggle() } label: {
          HStack(spacing: 5) {
            LucideIcon(name: list.attachmentsCollapsed ? "chevron-right" : "chevron-down", size: 13)
            Text("attachments").font(.system(size: 12, weight: .semibold))
            Text("\(visible.count)").font(Type.rowSmall).opacity(0.7)
            Spacer(minLength: 0)
          }
          .foregroundStyle(Theme.muted)
          .padding(.horizontal, 12).frame(minHeight: 40)
          .contentShape(Rectangle())
        }
        .buttonStyle(.raven)
        .accessibilityLabel("attachments")
        .accessibilityValue("\(visible.count), " + (list.attachmentsCollapsed ? "collapsed" : "expanded"))
        .accessibilityIdentifier("attachments-toggle")
        if !list.attachmentsCollapsed {
          ForEach(visible) { file in attachmentRow(file) }
          if visible.isEmpty {
            Text("photos, videos and pdfs you import appear here.")
              .font(Type.empty).foregroundStyle(Theme.muted)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 12).padding(.vertical, 10)
          }
        }
      }
      .padding(.horizontal, 8).padding(.top, 14)
    }
  }

  private func attachmentRow(_ file: FileAsset) -> some View {
    let kind = Attachments.kind(mime: file.mimeType, name: file.name)
    return HStack(spacing: 8) {
      LucideIcon(name: kind == .pdf ? "file-text" : kind == .video ? "film" : "file-image", size: 15).foregroundStyle(Theme.muted)
      Text(file.name).font(Type.row).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.leading, 12).padding(.trailing, 11)
    .frame(minHeight: 46)
    .contentShape(Rectangle())
    .onTapGesture {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      searching = false
      onOpenFile(FileRoute(id: file.id))
    }
    .onLongPressGesture(minimumDuration: Self.holdSeconds, maximumDistance: Self.holdSlop) {
      guard menu == nil else { return }
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      menu = ([
        MenuEntry(label: "rename", icon: "pencil") { onOpenFile(FileRoute(id: file.id, rename: true)) },
        MenuEntry(label: "save original", icon: "download") {
          Task {
            if let url = await app.namedFile(file) { ShareSheet.present([url]) } else { app.error = "could not open this attachment. sync and retry." }
          }
        },
      ], frames["file-" + file.id] ?? .zero)
    }
    .reportFrame("file-" + file.id, in: "screen")
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel("open attachment " + file.name)
    .accessibilityIdentifier("attachment-row")
    .accessibilityAction(named: "rename") { onOpenFile(FileRoute(id: file.id, rename: true)) }
  }

  // MARK: Rows (`.knowledge-file-scroll`)

  private var scroll: some View {
    ScrollView {
      LazyVStack(spacing: 1) {
        ForEach(rows) { row in
          if section == .trash { trashRow(row.note) } else { noteRow(row) }
        }
      }
      .padding(.horizontal, 8)
      if app.loaded && rows.isEmpty {
        Text(list.emptyText)
          .font(Type.empty).foregroundStyle(Theme.muted)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16).padding(.vertical, 18)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("empty-list")
      }
      if section == .files || section == .search { catalog }
      Color.clear.frame(height: 24)
    }
    .scrollDismissesKeyboard(.immediately)
    .refreshable { await app.syncNow() }
  }

  /// `.knowledge-file-row` on the phone: 46pt, 16pt title, the modified date
  /// at the trailing edge. Opens on tap; its actions open the way raven's rows
  /// do (the former Capacitor app's src/lib/longPress.ts): a steady 0.5 s press, or a short
  /// swipe left. Plain gestures, not a `Button`: a Button's own press
  /// recognizer outranks a long press, and the lift that ends a hold or a
  /// swipe must not also open the note underneath the menu.
  private func noteRow(_ row: NoteRow) -> some View {
    let note = row.note
    return HStack(spacing: 5) {
      if note.isBookmarked { LucideIcon(name: "bookmark", size: 11, filled: true).foregroundStyle(Theme.text) }
      VStack(alignment: .leading, spacing: 2) {
        Text(note.title).font(Type.row).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
        // A search hit says where it matched.
        if let found = row.excerpt, !found.isEmpty {
          excerpt(found).font(Type.rowSmall).foregroundStyle(Theme.muted).lineLimit(2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, row.excerpt == nil ? 0 : 7)
      if note.isPublic {
        LucideIcon(name: "globe", size: 12).foregroundStyle(Theme.muted).opacity(0.55).padding(.leading, 6)
          .accessibilityLabel("public")
      }
      Text(Self.shortDate(note.updatedAt)).font(Type.rowSmall).foregroundStyle(Theme.muted).padding(.trailing, 8)
    }
    .padding(.leading, 12).padding(.trailing, 3)
    .frame(minHeight: 46)
    .contentShape(Rectangle())
    .onTapGesture { open(note, offset: row.offset) }
    .onLongPressGesture(minimumDuration: Self.holdSeconds, maximumDistance: Self.holdSlop) {
      openRowMenu(note, haptic: .medium)
    }
    .simultaneousGesture(
      DragGesture(minimumDistance: 12, coordinateSpace: .local)
        .onChanged { drag in
          let dx = drag.translation.width, dy = drag.translation.height
          guard swiping != note.id, dx <= -Self.swipeDistance, abs(dx) > abs(dy) else { return }
          swiping = note.id
          openRowMenu(note, haptic: .light)
        }
        .onEnded { _ in swiping = nil }
    )
    .reportFrame(note.id, in: "screen")
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(note.title)
    .accessibilityIdentifier("note-row")
    .accessibilityValue((note.isBookmarked ? "bookmarked, " : "") + Self.shortDate(note.updatedAt) + (row.excerpt.map { $0.isEmpty ? "" : ", " + $0 } ?? ""))
    .accessibilityAction(named: note.isBookmarked ? "remove bookmark" : "bookmark") { app.setBookmarked(note.id, !note.isBookmarked) }
    .accessibilityAction(named: "move to trash") { app.moveToTrash(note.id) }
  }

  /// longPress.ts: HOLD_MS 500, SWIPE 56 (the scroll view's own hysteresis decides the slop in practice).
  static let holdSeconds: TimeInterval = 0.5
  static let holdSlop: CGFloat = 20
  static let swipeDistance: CGFloat = 56

  private func openRowMenu(_ note: Note, haptic: UIImpactFeedbackGenerator.FeedbackStyle) {
    guard menu == nil else { return }
    UIImpactFeedbackGenerator(style: haptic).impactOccurred()
    menu = ([
      MenuEntry(label: note.isBookmarked ? "remove bookmark" : "bookmark", icon: "bookmark") { app.setBookmarked(note.id, !note.isBookmarked) },
      MenuEntry(label: "move to trash", icon: "trash-2", destructive: true, separatorBefore: true) { app.moveToTrash(note.id) },
    ], frames[note.id] ?? .zero)
  }

  /// A trashed note: its title, then raven's two row buttons, restore
  /// (rotate-ccw) and delete forever (trash-2). It does not open: restore it first.
  private func trashRow(_ note: Note) -> some View {
    HStack(spacing: 0) {
      Text(note.title).font(Type.row).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("trash-row")
      trashButton("rotate-ccw", label: "restore \(note.title)") {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        app.restore(note.id)
      }
      trashButton("trash-2", label: "delete forever \(note.title)") {
        actionSheet = .confirmDestructive("delete forever", "delete \"\(note.title)\" forever? this cannot be undone.", "delete forever") {
          app.deleteForever(note.id)
        }
      }
    }
    .padding(.leading, 12).padding(.trailing, 3)
    .frame(minHeight: 46)
  }

  private func trashButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      LucideIcon(name: icon, size: 15).foregroundStyle(Theme.muted)
        .frame(width: 40, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.raven)
    .accessibilityLabel(label)
  }

  private func create() {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    // A note the user just created opens ready to type, not to read.
    if let note = app.createNote() { onOpen(NoteRoute(id: note.id, mode: .live, focusBody: true)) }
  }

  /// A search hit opens at its match.
  private func open(_ note: Note, offset: Int? = nil) {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    searching = false
    onOpen(NoteRoute(id: note.id, offset: offset))
  }

  /// `toLocaleDateString(undefined, { month: 'short', day: 'numeric' })`.
  static func shortDate(_ iso: String) -> String {
    guard let date = Timestamps.date(iso) else { return "" }
    return date.formatted(.dateTime.month(.abbreviated).day())
  }

  // MARK: Footer (`.knowledge-vault`)

  private var footer: some View {
    HStack(spacing: 9) {
      Text(AppConfig.appName).font(Type.footer.weight(.medium)).foregroundStyle(Theme.text)
      Button(action: onSettings) {
        LucideIcon(name: "settings", size: 15).foregroundStyle(Theme.muted).frame(width: 44, height: 44)
      }
      .buttonStyle(.raven)
      .accessibilityLabel("settings")
      .accessibilityIdentifier("settings-button")
      Spacer()
      SyncPill(sync: app.sync) { Task { await app.syncNow() } }
    }
    .padding(.horizontal, 16)
    .frame(height: 48)
    .overlay(alignment: .top) {
      if app.sync.busy { SyncBar(ratio: Self.ratio(app.sync)) } else { Rectangle().fill(Theme.border).frame(height: 1) }
    }
  }

  /// 0…1 while a delta is being applied, nil for an indeterminate bar.
  static func ratio(_ sync: SyncSnapshot) -> Double? {
    guard sync.busy, let progress = sync.progress, progress.total > 0 else { return nil }
    return min(1, Double(progress.done) / Double(progress.total))
  }
}
