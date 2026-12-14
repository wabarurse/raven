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
  @Environment(\.horizontalSizeClass) private var sizeClass

  init(app: AppModel) {
    self.app = app
    scans = app.scans
    goodnotes = app.goodnotes
  }

  /// A phone (compact width): the header takes two rows, the sections scroll sideways, the margins and the covers are smaller.
  private var compact: Bool { sizeClass == .compact }
  private var margin: CGFloat { compact ? 16 : 34 }

  private var shown: [NotebookRecord] {
    // The model's `records` is what makes this redraw; the section and the search are the library's own filter.
    _ = app.records
    return app.library.records(in: section, search: search)
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      sections
      ScrollView {
        if shown.isEmpty {
          empty
        } else {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 140 : 170, maximum: 230), spacing: compact ? 16 : 26, alignment: .top)], alignment: .leading, spacing: compact ? 22 : 30) {
            ForEach(shown) { record in
              Button { app.open(record.id) } label: { Card(app: app, record: record) }
                .buttonStyle(FlatButtonStyle())
                .contextMenu {
                  Button { draft = record.title; renaming = record } label: { Label("Rename", systemImage: "pencil") }
                  Button { app.toggleBookmark(record.id) } label: { Label(record.bookmarked ? "Remove bookmark" : "Bookmark", systemImage: record.bookmarked ? "bookmark.slash.fill" : "bookmark") }
                  Button(role: .destructive) { deleting = record } label: { Label("Delete", systemImage: "trash") }
                }
                .accessibilityIdentifier("notebook-\(record.title)")
            }
          }
          .padding(.horizontal, margin).padding(.top, 10).padding(.bottom, 40)
        }
      }
    }
    .background(Mono.bg)
    .fileImporter(isPresented: $pickingGoodnotes, allowedContentTypes: [Self.goodnotesType, .zip, .data]) { result in
      if case .success(let url) = result { goodnotes.importFile(url) }
    }
    .overlay { if goodnotes.isWorking { importingOverlay } }
    .alert(goodnotesAlertTitle, isPresented: Binding(get: { goodnotes.status != nil && !goodnotes.isWorking }, set: { if !$0 { goodnotes.dismiss() } })) {
      if case .done? = goodnotes.status { Button("Open") { goodnotes.openImported() } }
      Button(goodnotesAlertIsDone ? "Later" : "OK", role: .cancel) { goodnotes.dismiss() }
    } message: { Text(goodnotesAlertMessage) }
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
        VStack(spacing: 12) {
          HStack(spacing: 10) {
            title
            Spacer()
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
      TextField("Search notebooks", text: $search).font(Mono.body(14)).textInputAutocapitalization(.never).autocorrectionDisabled()
        .accessibilityIdentifier("library-search")
      if !search.isEmpty { Button { search = "" } label: { InkIcon(name: "x", size: 14).foregroundStyle(Mono.muted) } }
    }
    .padding(.horizontal, 14).frame(height: 40)
    .background(Mono.p2, in: Capsule()).overlay(Capsule().stroke(Mono.line, lineWidth: 1))
  }

  private var buttons: some View {
    HStack(spacing: 12) {
      scanButton
      importButton
      roundButton("sliders", id: "settings-button", label: "settings") { app.showSettings = true }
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

  static let goodnotesType = UTType(filenameExtension: "goodnotes") ?? .data

  /// Import a Goodnotes file (.goodnotes) as a new notebook.
  private var importButton: some View {
    Button { pickingGoodnotes = true } label: {
      Image(systemName: "square.and.arrow.down").font(.system(size: 18, weight: .regular)).foregroundStyle(Mono.fg).frame(width: 40, height: 40)
        .overlay(Circle().stroke(Color(hex: 0x3A3A3A), lineWidth: 1)).contentShape(Circle())
    }
    .buttonStyle(FlatButtonStyle()).accessibilityIdentifier("import-goodnotes-button").accessibilityLabel("import Goodnotes file")
  }

  private var importingOverlay: some View {
    VStack(spacing: 14) {
      ProgressView().tint(Mono.fg)
      Text("Importing from Goodnotes…").font(Mono.body(14)).foregroundStyle(Mono.fg)
    }
    .padding(28).background(Mono.p2, in: RoundedRectangle(cornerRadius: 16)).accessibilityIdentifier("goodnotes-importing")
    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black.opacity(0.35))
  }

  private var goodnotesAlertIsDone: Bool { if case .done? = goodnotes.status { return true } else { return false } }
  private var goodnotesAlertTitle: String {
    switch goodnotes.status {
    case .done(let s, _)?: return "Imported “\(s.title)”"
    case .failed?: return "Could not import"
    default: return ""
    }
  }
  private var goodnotesAlertMessage: String {
    switch goodnotes.status {
    case .done(let s, _)?: return s.message
    case .failed(let why)?: return why
    default: return ""
    }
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
      Text(search.isEmpty && section == .all ? "No notebooks yet" : "Nothing here").font(Mono.title(16)).foregroundStyle(Mono.fg)
      if search.isEmpty && section == .all { Text("Tap + to start one.").font(Mono.body(14)).foregroundStyle(Mono.muted) }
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
