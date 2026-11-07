import SwiftUI

enum NotebookSort: String, CaseIterable, Identifiable {
  case updated, created, title
  var id: String { rawValue }
  var label: String {
    switch self {
    case .updated: return "recently edited"
    case .created: return "recently created"
    case .title: return "title"
    }
  }
}

/// The notebook list: bookmarked first, then the chosen sort. "+ new" opens
/// the create sheet; long-press (context menu) or swipe for bookmark / delete.
struct NotebookListScreen: View {
  @EnvironmentObject private var model: AppModel
  @AppStorage("ravenh.sort") private var sortRaw = NotebookSort.updated.rawValue
  @State private var path: [String] = []
  @State private var creating = false
  @State private var showSettings = false
  @State private var pendingDelete: Hnote?
  @State private var error: String?

  private var sort: NotebookSort { NotebookSort(rawValue: sortRaw) ?? .updated }

  private var sorted: [Hnote] {
    model.hnotes.sorted { a, b in
      if a.isPinned != b.isPinned { return a.isPinned }
      switch sort {
      case .title: return a.displayTitle.localizedCaseInsensitiveCompare(b.displayTitle) == .orderedAscending
      case .created: return a.createdAt > b.createdAt
      case .updated: return a.updatedAt > b.updatedAt
      }
    }
  }

  var body: some View {
    NavigationStack(path: $path) {
      Group {
        if sorted.isEmpty {
          emptyState
        } else {
          List {
            ForEach(sorted) { hnote in
              NavigationLink(value: hnote.id) {
                NotebookRow(hnote: hnote)
              }
              .accessibilityIdentifier("notebook-row")
              .accessibilityValue(hnote.previewUrl == nil ? "no ink yet" : "has ink")
              .contextMenu { rowActions(hnote) }
              .swipeActions(edge: .leading) {
                Button { toggleBookmark(hnote) } label: {
                  Label(hnote.isPinned ? "unbookmark" : "bookmark", systemImage: hnote.isPinned ? "bookmark.slash" : "bookmark")
                }.tint(.orange)
              }
              .swipeActions(edge: .trailing) {
                Button(role: .destructive) { pendingDelete = hnote } label: { Label("delete", systemImage: "trash") }
              }
            }
          }
          .listStyle(.plain)
        }
      }
      .navigationTitle(Chrome.appName)
      .navigationBarTitleDisplayMode(.large)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button { showSettings = true } label: { Image(systemName: "gearshape") }
            .accessibilityLabel("settings")
            .accessibilityIdentifier("settings-button")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          Menu {
            Picker("sort", selection: $sortRaw) {
              ForEach(NotebookSort.allCases) { option in Text(option.label).tag(option.rawValue) }
            }
          } label: { Image(systemName: "arrow.up.arrow.down") }
            .accessibilityLabel("sort")
          Button { creating = true } label: { Image(systemName: "plus") }
            .accessibilityLabel("new notebook")
            .accessibilityIdentifier("new-notebook-button")
        }
      }
      .navigationDestination(for: String.self) { id in
        NotebookScreen(hnoteId: id, app: model)
      }
      .sheet(isPresented: $creating) {
        CreateNotebookSheet { layout, template in
          create(layout: layout, template: template)
        }
        .presentationDetents([.medium, .large])
      }
      .sheet(isPresented: $showSettings) {
        NavigationStack { SettingsScreen() }
      }
      .confirmationDialog("delete this handwritten note? this cannot be undone.", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
        Button("delete", role: .destructive) {
          if let hnote = pendingDelete { delete(hnote) }
          pendingDelete = nil
        }
        Button("cancel", role: .cancel) { pendingDelete = nil }
      }
      .alert("something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
        Button("ok", role: .cancel) {}
      } message: { Text(error ?? "") }
      .overlay(alignment: .bottom) { syncBadge }
    }
  }

  private var emptyState: some View {
    ContentUnavailableView {
      Label("no handwritten notes yet", systemImage: "pencil.and.scribble")
    } description: {
      Text(model.status.syncing && !model.hydrated ? "loading your notebooks from the server…" : "tap + to start a notebook.")
    } actions: {
      Button("new notebook") { creating = true }.buttonStyle(.borderedProminent)
    }
  }

  @ViewBuilder private var syncBadge: some View {
    if model.status.syncing {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text("syncing…").font(.footnote)
      }
      .padding(.horizontal, 12).padding(.vertical, 6)
      .background(.thinMaterial, in: Capsule())
      .padding(.bottom, 8)
      .transition(.opacity)
    }
  }

  @ViewBuilder private func rowActions(_ hnote: Hnote) -> some View {
    Button { toggleBookmark(hnote) } label: {
      Label(hnote.isPinned ? "remove bookmark" : "bookmark", systemImage: hnote.isPinned ? "bookmark.slash" : "bookmark")
    }
    Button(role: .destructive) { pendingDelete = hnote } label: { Label("delete", systemImage: "trash") }
  }

  private func create(layout: HnoteLayout, template: String) {
    do {
      let hnote = try model.repo.createHnote(layout: layout)
      try model.repo.createPage(hnote.id, template: template)
      model.changed()
      creating = false
      path.append(hnote.id)
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func toggleBookmark(_ hnote: Hnote) {
    do {
      _ = try model.repo.updateHnote(hnote.id, isPinned: !hnote.isPinned)
      model.changed()
    } catch { self.error = error.localizedDescription }
  }

  private func delete(_ hnote: Hnote) {
    do {
      try model.repo.deleteHnote(hnote.id)
      ViewportStore().forget(hnote.id)
      model.changed()
    } catch { self.error = error.localizedDescription }
  }
}

struct NotebookRow: View {
  let hnote: Hnote

  var body: some View {
    HStack(spacing: 12) {
      BlobThumbnail(url: hnote.previewUrl, template: nil)
        .frame(width: 44, height: 58)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(hnote.displayTitle).font(.body).lineLimit(1)
          if hnote.isPinned { Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(.orange) }
        }
        HStack(spacing: 6) {
          Text(hnote.layout == .infinite ? "infinite" : "pages")
          Text("·")
          Text(RelativeDate.string(hnote.updatedAt))
        }
        .font(.footnote).foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 2)
  }
}

/// A page preview (or template-coloured placeholder) loaded off the main
/// thread from the blob store; the ?v= cache-buster is part of the identity so
/// a rewritten preview reloads.
struct BlobThumbnail: View {
  let url: String?
  let template: String?
  @State private var image: UIImage?

  var body: some View {
    ZStack {
      Rectangle().fill(isDark ? Color(white: 0.12) : Color(white: 0.97))
      if let image {
        Image(uiImage: image).resizable().scaledToFill()
      }
    }
    .task(id: url) { await load() }
  }

  private var isDark: Bool { template == "dark" || template?.hasSuffix("-dark") == true }

  private func load() async {
    guard let file = HnotePdf.rawFileUrl(url) else { image = nil; return }
    let loaded: UIImage? = await Task.detached(priority: .utility) {
      guard let data = try? Data(contentsOf: file), let full = UIImage(data: data) else { return nil }
      return full.preparingThumbnail(of: CGSize(width: 240, height: 240 * max(0.5, full.size.height / max(full.size.width, 1)))) ?? full
    }.value
    image = loaded
  }
}

enum RelativeDate {
  private static let formatter: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .short
    return f
  }()
  static func string(_ iso: String) -> String {
    guard let date = Timestamps.date(iso) else { return iso }
    if Date().timeIntervalSince(date) < 60 { return "just now" }
    return formatter.localizedString(for: date, relativeTo: Date())
  }
}
