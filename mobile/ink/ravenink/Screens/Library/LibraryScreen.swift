import SwiftUI
import InkCore
import InkLibrary

/// The library: a wall of covers (each the notebook's first page, drawn by the engine on the notebook's real paper colour, with no border), a title and a
/// date under each. A header with the search and a round "+" (new notebook); the sections all / bookmarked / recent / PDFs; the sync status. A long press
/// (or a right click) on a cover: rename, bookmark, delete (which asks first).
struct LibraryScreen: View {
  @ObservedObject var app: AppModel
  @State private var section = LibrarySection.all
  @State private var search = ""
  @State private var renaming: NotebookRecord?
  @State private var draft = ""
  @State private var deleting: NotebookRecord?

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
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 26, alignment: .top)], alignment: .leading, spacing: 30) {
            ForEach(shown) { record in
              Button { app.open(record.id) } label: { Card(app: app, record: record) }
                .buttonStyle(FlatButtonStyle())
                .contextMenu {
                  Button { draft = record.title; renaming = record } label: { Label("Rename", systemImage: "pencil") }
                  Button { app.toggleBookmark(record.id) } label: { Label(record.bookmarked ? "Remove bookmark" : "Bookmark", systemImage: record.bookmarked ? "bookmark.slash" : "bookmark") }
                  Button(role: .destructive) { deleting = record } label: { Label("Delete", systemImage: "trash") }
                }
                .accessibilityIdentifier("notebook-\(record.title)")
            }
          }
          .padding(.horizontal, 34).padding(.top, 10).padding(.bottom, 40)
        }
      }
    }
    .background(Mono.bg)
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
    HStack(spacing: 12) {
      Text("Library").font(.system(size: 34, weight: .bold)).foregroundStyle(Mono.fg)
      Spacer()
      HStack(spacing: 8) {
        InkIcon(name: "search", size: 18).foregroundStyle(Mono.muted)
        TextField("Search notebooks", text: $search).font(Mono.body(14)).textInputAutocapitalization(.never).autocorrectionDisabled()
          .accessibilityIdentifier("library-search")
        if !search.isEmpty { Button { search = "" } label: { InkIcon(name: "x", size: 14).foregroundStyle(Mono.muted) } }
      }
      .padding(.horizontal, 14).frame(width: 280, height: 40)
      .background(Mono.p2, in: Capsule()).overlay(Capsule().stroke(Mono.line, lineWidth: 1))
      roundButton("sliders", id: "settings-button", label: "settings") { app.showSettings = true }
      roundButton("plus", id: "new-notebook-button", label: "new notebook") { app.newNotebook() }
    }
    .padding(.horizontal, 34).padding(.top, 26).padding(.bottom, 14)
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
    HStack(spacing: 6) {
      ForEach(LibrarySection.allCases, id: \.self) { s in
        let count = app.library.records(in: s).count
        Button { withAnimation(Mono.quick) { section = s } } label: {
          HStack(spacing: 6) {
            Text(s.title)
            if s != .all || count > 0 { Text("\(count)").foregroundStyle(section == s ? Color(hex: 0x555555) : Mono.dim) }
          }
          .font(Mono.body(14)).foregroundStyle(section == s ? Color.black : Mono.muted)
          .padding(.horizontal, 16).frame(height: 34)
          .background(section == s ? Color.white : Color.clear, in: Capsule())
        }
        .buttonStyle(FlatButtonStyle())
        .accessibilityIdentifier("section-\(s.rawValue)")
      }
      Spacer()
      SyncChip(app: app)
    }
    .padding(.horizontal, 34).padding(.bottom, 14)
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
