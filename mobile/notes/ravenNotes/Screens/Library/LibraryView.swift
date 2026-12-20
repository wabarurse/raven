import SwiftUI

/// The library that slides over the editor (direction D): "Notes" with sort and new, a search field that opens the
/// palette, the Notes / Trash filters, the pinned group and the rest (or the trash, each row with restore and delete
/// forever), the attachments, then the sync state and settings. Opening a note closes it. State and ordering live in
/// `NotesListModel`; every action is a call into `ShellModel` or `AppModel`.
struct LibraryView: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var shell: ShellModel
  @ObservedObject var list: NotesListModel

  @State private var menu: (entries: [MenuEntry], anchor: CGRect)?
  @State private var frames: [String: CGRect] = [:]

  private var trashing: Bool { shell.section == .trash }

  var body: some View {
    VStack(spacing: 0) {
      header
      searchButton
      pills
      scroll
      footer
    }
    .background(Theme.panel)
    .coordinateSpace(name: "library")
    .onPreferenceChange(FrameKey.self) { frames = $0 }
    .overlay { if let menu { AnchoredMenu(entries: menu.entries, anchor: menu.anchor) { self.menu = nil } } }
    .onChange(of: shell.section) { _, next in list.section = next }
    .onAppear { list.section = shell.section }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("library")
  }

  // MARK: Header

  private var header: some View {
    HStack(spacing: 4) {
      Text(shell.section.title).font(Type.paneTitle).foregroundStyle(Theme.strong)
        .accessibilityIdentifier("pane-title")
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 8)
      RoundButton(icon: "arrow-up-down", label: "change sort order", small: true, iconSize: 16) {
        menu = (NoteSort.allCases.map { option in
          MenuEntry(label: option.label, checked: option == list.sort, identifier: "sort-" + option.rawValue) { list.sort = option }
        }, frames["sort"] ?? .zero)
      }
      .reportFrame("sort", in: "library")
      .accessibilityIdentifier("sort-button")
      RoundButton(icon: "plus", label: "+ new", small: true) { shell.createNote() }
        .accessibilityIdentifier("library-new-button")
    }
    .padding(.leading, 16).padding(.trailing, 6).padding(.top, 6)
  }

  private var searchButton: some View {
    Button { shell.openPalette() } label: {
      HStack(spacing: 8) {
        LucideIcon(name: "search", size: 17, strokeWidth: 1.8)
        Text("Search notes")
        Spacer(minLength: 0)
        Text("⌘K").font(.system(size: 11)).padding(.horizontal, 5).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(hex: "#444444")))
      }
      .font(.system(size: 14)).foregroundStyle(Theme.muted)
      .padding(.horizontal, 14).frame(height: 40)
      .background(Capsule().fill(Theme.field))
      .overlay(Capsule().strokeBorder(Theme.border))
      .contentShape(Rectangle())
    }
    .buttonStyle(FlatPressStyle())
    .padding(.horizontal, 16).padding(.top, 10)
    .accessibilityLabel("search notes")
    .accessibilityIdentifier("search-button")
  }

  private var pills: some View {
    HStack(spacing: 2) {
      FilterPill(title: "Notes", count: app.notes.count, selected: !trashing) { shell.section = .files }
        .accessibilityLabel("files")
        .accessibilityIdentifier("files-pill")
      FilterPill(title: "Trash", count: app.trashed.count, icon: "trash-2", selected: trashing) { shell.section = .trash }
        .accessibilityLabel("trash (\(app.trashed.count))")
        .accessibilityIdentifier("trash-button")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10)
  }

  // MARK: Rows

  private var scroll: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        if trashing { trashRows } else { noteRows }
      }
      if !trashing { AttachmentsSection(list: list, menu: $menu, frames: frames) }
      Color.clear.frame(height: 16)
    }
    .refreshable { await app.syncNow() }
  }

  @ViewBuilder
  private var noteRows: some View {
    let groups = NotesListModel.groups(app.notes, sort: list.sort)
    if !groups.pinned.isEmpty {
      GroupLabel(title: "Pinned", count: groups.pinned.count)
      ForEach(groups.pinned) { noteRow($0.note).id("pinned-" + $0.id) }
    }
    if !groups.rest.isEmpty {
      GroupLabel(title: groups.pinned.isEmpty ? "All notes" : "Notes", count: groups.rest.count)
      ForEach(groups.rest) { noteRow($0.note).id("rest-" + $0.id) }
    }
    if app.loaded && app.notes.isEmpty { empty(list.emptyText) }
  }

  @ViewBuilder
  private var trashRows: some View {
    if app.trashed.isEmpty {
      if app.loaded { empty("Nothing in trash.") }
    } else {
      GroupLabel(title: "Trash", count: app.trashed.count, trailing: ("Empty trash", "empty-trash", { shell.confirmEmptyTrash() }))
      ForEach(NotesListModel.rows(app.trashed, section: .trash, sort: list.sort)) { trashRow($0.note) }
    }
  }

  private func empty(_ text: String) -> some View {
    Text(text).font(Type.empty).foregroundStyle(Theme.muted)
      .frame(maxWidth: .infinity)
      .padding(.horizontal, 24).padding(.vertical, 48)
      .accessibilityIdentifier("empty-list")
  }

  /// `.nrow`: 58pt; the open note's row is lifted. Plain gestures, not a `Button`: a Button's press recognizer
  /// outranks a long press, and the lift that ends a hold must not also open the note under the menu.
  private func noteRow(_ note: Note) -> some View {
    let selected = note.id == shell.openId
    return HStack(spacing: 7) {
      if note.isBookmarked { LucideIcon(name: "bookmark", size: 14, strokeWidth: 1.5, filled: true).foregroundStyle(Theme.muted) }
      Text(note.title.isEmpty ? "Untitled" : note.title).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.strong).lineLimit(1).truncationMode(.tail)
      if note.isPublic { LucideIcon(name: "globe", size: 13).foregroundStyle(Theme.muted).accessibilityLabel("public") }
      Spacer(minLength: 6)
      Text(LibraryDate.short(note.updatedAt)).font(.system(size: 13)).foregroundStyle(Theme.muted)
    }
    .padding(.horizontal, 16)
    .frame(height: 58)
    .background(selected ? Theme.hover : Color.clear)
    .contentShape(Rectangle())
    .onTapGesture {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      shell.open(id: note.id)
    }
    .onLongPressGesture(minimumDuration: Self.holdSeconds, maximumDistance: Self.holdSlop) {
      openRowMenu(note)
    }
    .reportFrame(note.id, in: "library")
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityLabel(note.title)
    .accessibilityIdentifier("note-row")
    .accessibilityValue((note.isBookmarked ? "pinned, " : "") + (note.isPublic ? "public, " : "") + LibraryDate.short(note.updatedAt))
    .accessibilityAction(named: note.isBookmarked ? "unpin" : "pin") { shell.togglePin(note.id) }
    .accessibilityAction(named: "move to trash") { shell.trash(note.id) }
  }

  /// longPress.ts: HOLD_MS 500.
  static let holdSeconds: TimeInterval = 0.5
  static let holdSlop: CGFloat = 20

  private func openRowMenu(_ note: Note) {
    guard menu == nil else { return }
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    menu = ([
      MenuEntry(label: note.isBookmarked ? "Unpin" : "Pin", icon: "bookmark", identifier: "row-pin") { shell.togglePin(note.id) },
      MenuEntry(label: note.isPublic ? "Make private" : "Make public", icon: "globe", identifier: "row-public") { shell.togglePublic(note.id) },
      MenuEntry(label: "Move to trash", icon: "trash-2", destructive: true, separatorBefore: true, identifier: "row-trash") { shell.trash(note.id) },
    ], frames[note.id] ?? .zero)
  }

  /// A trashed note: its title, then restore and delete forever. It does not open: restore it first.
  private func trashRow(_ note: Note) -> some View {
    HStack(spacing: 6) {
      Text(note.title.isEmpty ? "Untitled" : note.title).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.strong).lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("trash-row")
      trashButton("rotate-ccw", label: "restore \(note.title)") {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        shell.restore(note.id)
      }
      trashButton("x", label: "delete forever \(note.title)") { shell.confirmDeleteForever(note) }
    }
    .padding(.leading, 16).padding(.trailing, 12)
    .frame(height: 58)
  }

  private func trashButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      LucideIcon(name: icon, size: 15, strokeWidth: 1.8).foregroundStyle(Theme.icon)
        .frame(width: 34, height: 34)
        .overlay(Circle().strokeBorder(Theme.ring))
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(FlatPressStyle())
    .accessibilityLabel(label)
  }

  // MARK: Footer

  private var footer: some View {
    HStack(spacing: 9) {
      SyncPill(sync: app.sync, identifier: "library-sync-pill") { Task { await app.syncNow() } }
      Spacer()
      Button { shell.openSettings() } label: {
        LucideIcon(name: "sliders-horizontal", size: 22, strokeWidth: 1.7).foregroundStyle(Theme.icon).frame(width: 44, height: 44).contentShape(Rectangle())
      }
      .buttonStyle(FlatPressStyle())
      .accessibilityLabel("settings")
      .accessibilityIdentifier("settings-button")
    }
    .padding(.horizontal, 16)
    .frame(height: 52)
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

/// The modified date of a row: the time today, "Yesterday", else "Dec 19" (`dshort` in the prototype).
enum LibraryDate {
  static func short(_ iso: String, now: Date = Date(), calendar: Calendar = .current) -> String {
    guard let date = Timestamps.date(iso) else { return "" }
    if calendar.isDate(date, inSameDayAs: now) { return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute()) }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
    return date.formatted(.dateTime.month(.abbreviated).day())
  }
}

/// The imported images, videos and PDFs under the notes: a section that folds (and remembers). A row opens the file;
/// a long press offers rename and save original.
struct AttachmentsSection: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var shell: ShellModel
  @ObservedObject var list: NotesListModel
  @Binding var menu: (entries: [MenuEntry], anchor: CGRect)?
  let frames: [String: CGRect]

  var body: some View {
    let visible = NotesListModel.attachments(app.files, query: "")
    VStack(spacing: 1) {
      Button { list.attachmentsCollapsed.toggle() } label: {
        HStack(spacing: 5) {
          LucideIcon(name: list.attachmentsCollapsed ? "chevron-right" : "chevron-down", size: 13)
          Text("attachments").font(.system(size: 12, weight: .semibold))
          Text("\(visible.count)").font(Type.rowSmall).opacity(0.7)
          Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.muted)
        .padding(.horizontal, 16).frame(minHeight: 40)
        .contentShape(Rectangle())
      }
      .buttonStyle(.raven)
      .accessibilityLabel("attachments")
      .accessibilityValue("\(visible.count), " + (list.attachmentsCollapsed ? "collapsed" : "expanded"))
      .accessibilityIdentifier("attachments-toggle")
      if !list.attachmentsCollapsed {
        ForEach(visible) { file in row(file) }
        if visible.isEmpty {
          Text("photos, videos and pdfs you import appear here.")
            .font(Type.empty).foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
      }
    }
    .padding(.top, 14)
  }

  private func row(_ file: FileAsset) -> some View {
    let kind = Attachments.kind(mime: file.mimeType, name: file.name)
    return HStack(spacing: 8) {
      LucideIcon(name: kind == .pdf ? "file-text" : kind == .video ? "film" : "file-image", size: 15).foregroundStyle(Theme.muted)
      Text(file.name).font(Type.row).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 46)
    .contentShape(Rectangle())
    .onTapGesture {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      shell.file = FileRoute(id: file.id)
    }
    .onLongPressGesture(minimumDuration: LibraryView.holdSeconds, maximumDistance: LibraryView.holdSlop) {
      guard menu == nil else { return }
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      menu = ([
        MenuEntry(label: "Rename", icon: "pencil") { shell.file = FileRoute(id: file.id, rename: true) },
        MenuEntry(label: "Save original", icon: "download") {
          Task {
            if let url = await app.namedFile(file) { ShareSheet.present([url]) } else { app.error = "could not open this attachment. sync and retry." }
          }
        },
      ], frames["file-" + file.id] ?? .zero)
    }
    .reportFrame("file-" + file.id, in: "library")
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel("open attachment " + file.name)
    .accessibilityIdentifier("attachment-row")
    .accessibilityAction(named: "rename") { shell.file = FileRoute(id: file.id, rename: true) }
  }
}
