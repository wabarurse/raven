import SwiftUI
import UniformTypeIdentifiers
import InkCore
import InkLibrary

/// The library: a wall of covers (each the notebook's first page, drawn by the engine on the notebook's real paper colour, with no border), a title and a
/// date under each. A header with the search and a round "+" (new notebook); the sections all / bookmarked / recent / PDFs; the sync status. A long press
/// (or a right click) on a cover: rename, bookmark, delete (which asks first).
struct LibraryScreen: View {
  @ObservedObject var app: AppModel
  /// Watched here so the section's count follows the pool.
  @ObservedObject private var scans: ScansModel
  @ObservedObject private var goodnotes: GoodnotesImportModel
  @State private var pickingGoodnotes = false
  @State private var section = LibrarySection.all
  @State private var search = ""
  @State private var renaming: NotebookRecord?
  @State private var draft = ""
  @State private var deleting: NotebookRecord?
  @State private var naming = false
  @State private var folderDraft = ""
  @State private var renamingFolder: FolderRecord?
  @State private var deletingFolder: FolderRecord?
  @State private var moving: MoveRequest?
  @Environment(\.horizontalSizeClass) private var sizeClass

  init(app: AppModel) {
    self.app = app
    scans = app.scans
    goodnotes = app.goodnotes
  }

  /// A phone (compact width): the header takes two rows, the sections scroll sideways, the margins and the covers are smaller.
  private var compact: Bool { sizeClass == .compact }
  private var margin: CGFloat { compact ? 16 : 34 }

  private var shown: LibraryListing {
    // The model's `records` and `folders` are what make this redraw; the folder, the section and the search are the library's own filter.
    _ = app.records
    _ = app.folders
    return app.library.listing(in: app.currentFolder, section: section, search: search, sort: app.sort)
  }

  private var searching: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  var body: some View {
    VStack(spacing: 0) {
      header
      sections
      if app.currentFolder != nil && !searching && section == .all { breadcrumb }
      let listing = shown
      let counts = app.library.notebookCounts()
      ScrollView {
        if listing.isEmpty {
          empty
        } else {
          if !listing.folders.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 150 : 210, maximum: 320), spacing: compact ? 12 : 16, alignment: .top)], alignment: .leading, spacing: compact ? 12 : 16) {
              ForEach(listing.folders) { folder in
                Button { search = ""; app.openFolder(folder.id) } label: {
                  FolderTile(folder: folder, count: counts[folder.id] ?? 0, path: searching ? app.library.pathText(to: app.library.parentID(of: folder)) : nil)
                }
                .buttonStyle(FlatButtonStyle())
                .contextMenu {
                  Button { folderDraft = folder.name; renamingFolder = folder } label: { Label("Rename", systemImage: "pencil") }
                  Button { moving = .folder(folder.id) } label: { Label("Move to folder", systemImage: "folder") }
                  Button(role: .destructive) { askToDelete(folder) } label: { Label("Delete", systemImage: "trash") }
                }
                .accessibilityIdentifier("folder-\(folder.name)")
              }
            }
            .padding(.horizontal, margin).padding(.top, 10).padding(.bottom, listing.notebooks.isEmpty ? 40 : 18)
          }
          if !listing.notebooks.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 140 : 170, maximum: 230), spacing: compact ? 16 : 26, alignment: .top)], alignment: .leading, spacing: compact ? 22 : 30) {
              ForEach(listing.notebooks) { record in
                Button { app.open(record.id) } label: { Card(app: app, record: record, place: searching ? app.library.folderID(of: record).map { app.library.pathText(to: $0) } : nil) }
                  .buttonStyle(FlatButtonStyle())
                  .contextMenu {
                    Button { draft = record.title; renaming = record } label: { Label("Rename", systemImage: "pencil") }
                    Button { app.toggleBookmark(record.id) } label: { Label(record.bookmarked ? "Remove bookmark" : "Bookmark", systemImage: record.bookmarked ? "bookmark.slash.fill" : "bookmark") }
                    Button { moving = .notebook(record.id) } label: { Label("Move to folder", systemImage: "folder") }
                    Button(role: .destructive) { deleting = record } label: { Label("Delete", systemImage: "trash") }
                  }
                  .accessibilityIdentifier("notebook-\(record.title)")
              }
            }
            .padding(.horizontal, margin).padding(.top, listing.folders.isEmpty ? 10 : 0).padding(.bottom, 40)
          }
        }
      }
    }
    .background(Mono.bg)
    .fileImporter(isPresented: $pickingGoodnotes, allowedContentTypes: [Self.goodnotesType, .zip, .data], allowsMultipleSelection: true) { result in
      if case .success(let urls) = result { goodnotes.importFiles(urls) }
    }
    .alert("New folder", isPresented: $naming) {
      TextField("Name", text: $folderDraft)
      Button("Cancel", role: .cancel) {}
      Button("Create") { app.createFolder(named: folderDraft) }
    }
    .alert("Rename folder", isPresented: Binding(get: { renamingFolder != nil }, set: { if !$0 { renamingFolder = nil } })) {
      TextField("Name", text: $folderDraft)
      Button("Cancel", role: .cancel) {}
      Button("Rename") { if let renamingFolder { app.renameFolder(renamingFolder.id, to: folderDraft) } }
    }
    .alert("Can't do that", isPresented: Binding(get: { app.folderProblem != nil }, set: { if !$0 { app.folderProblem = nil } })) {
      Button("OK", role: .cancel) {}
    } message: { Text(app.folderProblem ?? "") }
    .confirmationDialog("Delete the folder “\(deletingFolder?.name ?? "")”?", isPresented: Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } }), titleVisibility: .visible) {
      Button("Move its contents up and delete the folder") { if let deletingFolder { app.deleteFolder(deletingFolder.id, contents: false) } }
        .accessibilityIdentifier("delete-folder-keep")
      Button("Delete the folder and everything in it", role: .destructive) { if let deletingFolder { app.deleteFolder(deletingFolder.id, contents: true) } }
        .accessibilityIdentifier("delete-folder-contents")
      Button("Cancel", role: .cancel) {}
    } message: { Text("It has notebooks or folders in it.") }
    .sheet(item: $moving) { request in FolderPickerSheet(app: app, request: request) }
    .alert("Rename notebook", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
      TextField("Title", text: $draft)
      Button("Cancel", role: .cancel) {}
      Button("Rename") { if let renaming { app.rename(renaming.id, to: draft) } }
    }
    .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
      Button("Delete notebook", role: .destructive) { if let deleting { app.delete(deleting.id) } }
      Button("Cancel", role: .cancel) {}
    } message: { Text("It is removed from this device and, once synced, from your other devices.") }
  }

  // MARK: Header

  private var header: some View {
    Group {
      if compact {
        // Six round buttons and the title do not fit one phone row (the title would shrink to "L…"): the title gets its own.
        VStack(alignment: .leading, spacing: 12) {
          title
          HStack(spacing: 10) {
            Spacer(minLength: 0)
            buttons
          }
          searchField.frame(maxWidth: .infinity)
        }
      } else {
        HStack(spacing: 12) {
          title
          Spacer()
          searchField.frame(width: 280)
          buttons
        }
      }
    }
    .padding(.horizontal, margin).padding(.top, compact ? 12 : 26).padding(.bottom, 14)
  }

  private var title: some View {
    Text("Library").font(.system(size: compact ? 30 : 34, weight: .bold)).foregroundStyle(Mono.fg).lineLimit(1)
  }

  private var searchField: some View {
    HStack(spacing: 8) {
      InkIcon(name: "search", size: 18).foregroundStyle(Mono.muted)
      TextField("Search all folders", text: $search).font(Mono.body(14)).textInputAutocapitalization(.never).autocorrectionDisabled()
        .accessibilityIdentifier("library-search")
      if !search.isEmpty { Button { search = "" } label: { InkIcon(name: "x", size: 14).foregroundStyle(Mono.muted) }.accessibilityIdentifier("library-search-clear").accessibilityLabel("clear search") }
    }
    .padding(.horizontal, 14).frame(height: 40)
    .background(Mono.p2, in: Capsule()).overlay(Capsule().stroke(Mono.line, lineWidth: 1))
  }

  private var buttons: some View {
    HStack(spacing: 12) {
      sortMenu
      scanButton
      importButton
      roundButton("sliders", id: "settings-button", label: "settings") { app.showSettings = true }
      folderButton
      roundButton("plus", id: "new-notebook-button", label: "new notebook") { app.newNotebook() }
    }
  }

  /// Scan pages into a notebook: the scanner, then a sheet asks which notebook (or a new one). Scans not yet added wait in the inbox, one tap away.
  @ViewBuilder
  private var scanButton: some View {
    let waiting = scans.pending.count
    if scans.isSupported && waiting == 0 {
      Button { app.scanFromLibrary() } label: { scanIcon }
        .buttonStyle(FlatButtonStyle()).accessibilityIdentifier("library-scan-button").accessibilityLabel("scan pages")
    } else if scans.isSupported || waiting > 0 {
      Menu {
        if scans.isSupported { Button { app.scanFromLibrary() } label: { Label("Scan pages", systemImage: "doc.viewfinder") }.accessibilityIdentifier("library-scan-new") }
        Button { app.showScanInbox = true } label: { Label("Scans waiting (\(waiting))", systemImage: "tray") }.accessibilityIdentifier("library-scan-inbox")
      } label: { scanIcon.overlay(alignment: .topTrailing) { Circle().fill(Color.white).frame(width: 9, height: 9).offset(x: 1, y: -1) } }
        .accessibilityIdentifier("library-scan-button").accessibilityLabel("scan pages, \(waiting) waiting")
    }
  }

  /// A new folder in the folder the library shows.
  private var folderButton: some View {
    Button { folderDraft = ""; naming = true } label: {
      Image(systemName: "folder.badge.plus").font(.system(size: 17, weight: .regular)).foregroundStyle(Mono.fg).frame(width: 40, height: 40)
        .overlay(Circle().stroke(Color(hex: 0x3A3A3A), lineWidth: 1)).contentShape(Circle())
    }
    .buttonStyle(FlatButtonStyle()).accessibilityIdentifier("new-folder-button").accessibilityLabel("new folder")
  }

  private func askToDelete(_ folder: FolderRecord) {
    if app.isEmpty(folder: folder.id) { app.deleteFolder(folder.id, contents: false) } else { deletingFolder = folder }
  }

  /// Library › math117 › Problem Sets, each a way back up, and a back button for one level.
  private var breadcrumb: some View {
    HStack(spacing: 6) {
      Button { app.goUp() } label: {
        InkIcon(name: "back", size: 18).foregroundStyle(Mono.fg).frame(width: 36, height: 34).contentShape(Rectangle())
      }
      .buttonStyle(FlatButtonStyle()).accessibilityIdentifier("folder-back").accessibilityLabel("up one folder")
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          crumb("Library", id: nil)
          ForEach(app.library.path(to: app.currentFolder)) { folder in
            Text("›").font(Mono.body(14)).foregroundStyle(Mono.dim)
            crumb(folder.name, id: folder.id)
          }
        }
      }
    }
    .padding(.horizontal, margin - 8).padding(.bottom, 10)
    .accessibilityElement(children: .contain).accessibilityIdentifier("breadcrumb")
  }

  private func crumb(_ name: String, id: UUID?) -> some View {
    let here = id == app.currentFolder
    return Button { app.openFolder(id) } label: {
      Text(name).font(Mono.title(14)).foregroundStyle(here ? Mono.fg : Mono.muted).lineLimit(1).padding(.horizontal, 6).frame(height: 34)
    }
    .buttonStyle(FlatButtonStyle()).accessibilityIdentifier("crumb-\(id == nil ? "Library" : name)")
  }

  /// The order of the notebooks (ravenh's: modified, created, title).
  private var sortMenu: some View {
    Menu {
      Picker("Sort", selection: $app.sort) {
        ForEach(LibrarySort.allCases, id: \.self) { Text($0.label).tag($0) }
      }
    } label: {
      Image(systemName: "arrow.up.arrow.down").font(.system(size: 17, weight: .regular)).foregroundStyle(Mono.fg).frame(width: 40, height: 40)
        .overlay(Circle().stroke(Color(hex: 0x3A3A3A), lineWidth: 1)).contentShape(Circle())
    }
    .accessibilityIdentifier("library-sort").accessibilityLabel("sort")
  }

  static let goodnotesType = UTType(filenameExtension: "goodnotes") ?? .data

  /// Import Goodnotes files (.goodnotes, several at once) as new notebooks.
  private var importButton: some View {
    Button { pickingGoodnotes = true } label: {
      Image(systemName: "square.and.arrow.down").font(.system(size: 18, weight: .regular)).foregroundStyle(Mono.fg).frame(width: 40, height: 40)
        .overlay(Circle().stroke(Color(hex: 0x3A3A3A), lineWidth: 1)).contentShape(Circle())
    }
    .buttonStyle(FlatButtonStyle()).accessibilityIdentifier("import-goodnotes-button").accessibilityLabel("import Goodnotes files")
  }

  private var scanIcon: some View {
    Image(systemName: "doc.viewfinder").font(.system(size: 18, weight: .regular)).foregroundStyle(Mono.fg).frame(width: 40, height: 40)
      .overlay(Circle().stroke(Color(hex: 0x3A3A3A), lineWidth: 1)).contentShape(Circle())
  }

  private func roundButton(_ icon: String, id: String, label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      InkIcon(name: icon, size: 20, strokeWidth: 1.6).foregroundStyle(Mono.fg).frame(width: 40, height: 40)
        .overlay(Circle().stroke(Color(hex: 0x3A3A3A), lineWidth: 1))
        .contentShape(Circle())
    }
    .buttonStyle(FlatButtonStyle())
    .accessibilityIdentifier(id).accessibilityLabel(label)
  }

  // MARK: Sections and the sync status

  private var sections: some View {
    Group {
      if compact {
        // A phone: the sections scroll sideways, the sync status is a line of its own under them.
        VStack(alignment: .leading, spacing: 8) {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) { sectionButtons }.padding(.horizontal, margin)
          }
          SyncChip(app: app).padding(.horizontal, margin)
        }
        .padding(.bottom, 12)
      } else {
        HStack(spacing: 6) {
          sectionButtons
          Spacer()
          SyncChip(app: app)
        }
        .padding(.horizontal, margin).padding(.bottom, 14)
      }
    }
  }

  private var sectionButtons: some View {
    ForEach(LibrarySection.tabs, id: \.self) { s in
      let count = app.library.records(in: s).count
      Button { withAnimation(Mono.quick) { section = s } } label: {
        HStack(spacing: 6) {
          Text(s.title).lineLimit(1)
          if s != .all || count > 0 { Text("\(count)").foregroundStyle(section == s ? Color(hex: 0x555555) : Mono.dim) }
        }
        .font(Mono.body(14)).foregroundStyle(section == s ? Color.black : Mono.muted)
        .padding(.horizontal, 16).frame(height: 34)
        .background(section == s ? Color.white : Color.clear, in: Capsule())
        .fixedSize()
      }
      .buttonStyle(FlatButtonStyle())
      .accessibilityIdentifier("section-\(s.rawValue)")
    }
  }

  private var empty: some View {
    VStack(spacing: 10) {
      InkIcon(name: "pages", size: 34, strokeWidth: 1.2).foregroundStyle(Mono.dim)
      let topLevel = app.currentFolder == nil
      Text(search.isEmpty && section == .all ? (topLevel ? "No notebooks yet" : "This folder is empty") : "Nothing here").font(Mono.title(16)).foregroundStyle(Mono.fg)
      if search.isEmpty && section == .all && !topLevel {
        Text("Tap + to start a notebook here, or move one in from its menu.").font(Mono.body(14)).foregroundStyle(Mono.muted)
      } else if search.isEmpty && section == .all {
        Text("Tap + to start one.").font(Mono.body(14)).foregroundStyle(Mono.muted)
        Button { app.showSettings = true } label: {
          Text("Coming from ravenh? Import your notebooks (settings)").font(Mono.body(13)).underline().foregroundStyle(Mono.muted)
        }
        .buttonStyle(FlatButtonStyle()).padding(.top, 6).accessibilityIdentifier("library-import-hint")
      }
    }
    .frame(maxWidth: .infinity).padding(.top, 120)
    .accessibilityIdentifier("library-empty")
  }
}

/// "Synced 2 min ago": the sync's state, one line; tap it for the settings.
struct SyncChip: View {
  @ObservedObject var app: AppModel

  var body: some View {
    Button { app.showSettings = true } label: {
      HStack(spacing: 7) {
        Circle().fill(app.syncStatus.isProblem ? Mono.muted : Mono.fg).frame(width: 7, height: 7)
        Text(app.syncStatus.summary).font(Mono.body(13)).foregroundStyle(Mono.muted).lineLimit(1)
      }
    }
    .buttonStyle(FlatButtonStyle())
    .accessibilityIdentifier("sync-status")
    .accessibilityLabel(app.syncStatus.summary)
  }
}

/// One notebook: its cover, its title, its pages and date, and whether it is on the server.
private struct Card: View {
  @ObservedObject var app: AppModel
  let record: NotebookRecord
  /// Where the notebook is (a search result across folders says so), nil in a folder's own listing.
  var place: String?
  @State private var image: UIImage?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ZStack(alignment: .topTrailing) {
        // The cover is the first page itself: its paper colour (no border: the page colours are never black), its ink.
        Rectangle().fill(record.coverTone == .light ? Color.white : Color(red: 0x2B / 255, green: 0x2B / 255, blue: 0x2B / 255))
          .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
          .aspectRatio(PageSize.standard.x / PageSize.standard.y, contentMode: .fit)
          .clipShape(RoundedRectangle(cornerRadius: 4))
        if record.bookmarked { InkIcon(name: "bm", size: 20, filled: true).foregroundStyle(record.coverTone == .light ? Color.black : Color.white).padding(.trailing, 8) }
      }
      .overlay(alignment: .bottomLeading) {
        if record.hasPDF { Text("PDF").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 3).background(Color.black, in: RoundedRectangle(cornerRadius: 5)).overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(hex: 0x444444), lineWidth: 1)).padding(8) }
      }
      .task(id: "\(record.id)-\(record.editedAt.timeIntervalSince1970)") { image = await app.previews.cover(of: record) }
      Text(record.title).font(Mono.title(14)).foregroundStyle(Mono.fg).lineLimit(2).multilineTextAlignment(.leading)
      if let place { Text(place).font(Mono.caption(12)).foregroundStyle(Mono.muted).lineLimit(1).accessibilityIdentifier("place-\(record.title)") }
      HStack(spacing: 6) {
        Text("\(record.pageCount) \(record.pageCount == 1 ? "page" : "pages") · \(Self.date(record.editedAt))").font(Mono.caption(12)).foregroundStyle(Mono.muted).lineLimit(1)
        Spacer(minLength: 0)
        InkIcon(name: syncIcon, size: 15).foregroundStyle(Mono.dim)
      }
    }
  }

  private var syncIcon: String {
    if !app.settings.isSyncAvailable { return "coff" }
    if record.sync.dirty { return "cup" }
    return record.sync.serverRevision > 0 ? "cok" : "cup"
  }

  private static let dayFormat: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "MMM d"
    return f
  }()
  private static let timeFormat: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f
  }()

  static func date(_ date: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(date) { return "Today, " + timeFormat.string(from: date) }
    if calendar.isDateInYesterday(date) { return "Yesterday" }
    return dayFormat.string(from: date)
  }
}

/// One folder: an icon, its name, how many notebooks are inside (at any depth), and, in a search, where it is.
private struct FolderTile: View {
  let folder: FolderRecord
  let count: Int
  var path: String?

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "folder.fill").font(.system(size: 22)).foregroundStyle(Mono.navIcon).frame(width: 30)
      VStack(alignment: .leading, spacing: 3) {
        Text(folder.name).font(Mono.title(15)).foregroundStyle(Mono.fg).lineLimit(1)
        Text(caption).font(Mono.caption(12)).foregroundStyle(Mono.muted).lineLimit(1)
      }
      Spacer(minLength: 0)
      InkIcon(name: "chevr", size: 14).foregroundStyle(Mono.dim)
    }
    .padding(.horizontal, 14).frame(height: 64)
    .background(Mono.p2, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Mono.line, lineWidth: 1))
    .contentShape(RoundedRectangle(cornerRadius: 12))
  }

  private var caption: String {
    let inside = "\(count) \(count == 1 ? "notebook" : "notebooks")"
    if let path, !path.isEmpty { return "in \(path) · \(inside)" }
    return inside
  }
}

/// What the folder picker moves.
enum MoveRequest: Identifiable, Equatable {
  case notebook(UUID)
  case folder(UUID)

  var id: UUID {
    switch self {
    case .notebook(let id), .folder(let id): return id
    }
  }
}

/// "Move to folder": the tree of folders as a list, the top first; a folder can't go into itself or what is inside it.
struct FolderPickerSheet: View {
  @ObservedObject var app: AppModel
  let request: MoveRequest
  @Environment(\.dismiss) private var dismiss

  private struct Row: Identifiable {
    let folder: FolderRecord
    let depth: Int
    var id: UUID { folder.id }
  }

  private var current: UUID? {
    switch request {
    case .notebook(let id): return app.library.record(id).flatMap { app.library.folderID(of: $0) }
    case .folder(let id): return app.library.folderOf(id).flatMap { app.library.parentID(of: $0) }
    }
  }

  private var blocked: Set<UUID> {
    if case .folder(let id) = request { return app.library.subtree(of: id) }
    return []
  }

  private var rows: [Row] {
    _ = app.folders
    var out: [Row] = []
    func add(_ parent: UUID?, _ depth: Int) {
      let children = app.library.folders.filter { app.library.parentID(of: $0) == parent }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
      for folder in children {
        out.append(Row(folder: folder, depth: depth))
        if depth < NotebookLibrary.maxFolderDepth { add(folder.id, depth + 1) }
      }
    }
    add(nil, 0)
    return out
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("Cancel") { dismiss() }.font(Mono.title(15)).accessibilityIdentifier("folder-picker-cancel")
        Spacer()
        Text("Move to folder").font(Mono.title(17))
        Spacer()
        Color.clear.frame(width: 60, height: 1)
      }
      .padding(.horizontal, 24).frame(height: 60)
      Divider().overlay(Mono.line)
      ScrollView {
        VStack(spacing: 0) {
          pickRow(name: "Library (top)", depth: 0, id: nil, icon: "tray.full", identifier: "folder-picker-top")
          ForEach(rows) { row in
            pickRow(name: row.folder.name, depth: row.depth, id: row.folder.id, icon: "folder", identifier: "folder-picker-\(row.folder.name)")
              .disabled(blocked.contains(row.folder.id)).opacity(blocked.contains(row.folder.id) ? 0.35 : 1)
          }
        }
        .padding(.vertical, 6)
      }
    }
    .background(Mono.bg).preferredColorScheme(.dark)
    .presentationDetents([.medium, .large])
    .accessibilityIdentifier("folder-picker")
  }

  private func pickRow(name: String, depth: Int, id: UUID?, icon: String, identifier: String) -> some View {
    Button {
      let done: Bool
      switch request {
      case .notebook(let notebook): done = app.moveNotebook(notebook, to: id)
      case .folder(let folder): done = app.moveFolder(folder, to: id)
      }
      if done { dismiss() }
    } label: {
      HStack(spacing: 12) {
        Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Mono.navIcon).frame(width: 24)
        Text(name).font(Mono.body(16)).foregroundStyle(Mono.fg).lineLimit(1)
        Spacer()
        if id == current { Image(systemName: "checkmark").foregroundStyle(Mono.fg) }
      }
      .padding(.leading, 24 + CGFloat(depth) * 22).padding(.trailing, 24).frame(height: 48).contentShape(Rectangle())
    }
    .buttonStyle(FlatButtonStyle()).accessibilityIdentifier(identifier)
  }
}
