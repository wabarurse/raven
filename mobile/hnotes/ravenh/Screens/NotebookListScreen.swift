import SwiftUI

enum NotebookSort: String, CaseIterable, Identifiable {
  case updated, created, title
  var id: String { rawValue }
  /// LibraryHeader's sort menu wording.
  var label: String {
    switch self {
    case .title: return "file name (a to z)"
    case .updated: return "modified time (new to old)"
    case .created: return "created time (new to old)"
    }
  }
}

/// The header's three places (LibraryHeader `section`).
enum ListSection: String { case files, search, bookmarks }

enum Route: Hashable {
  case notebook(String)
  case settings
}

/// The Handwritten tab of the raven app (HnotesTab.svelte + HnoteList.svelte,
/// layout "full"): one header row — "handwritten", files / search / bookmarks,
/// then + new and sort — phone-sized rows (bookmark flag, title, modified
/// date), the "ravenh" footer with the sync pill. Long-press or swipe a row
/// left for bookmark / delete; "+ new" opens the create sheet; pull down to
/// sync now.
struct NotebookListScreen: View {
  @EnvironmentObject private var model: AppModel
  @AppStorage("ravenh.sort") private var sortRaw = NotebookSort.updated.rawValue
  @State private var path: [Route] = []
  @State private var section = ListSection.files
  @State private var query = ""
  @State private var creating = false
  @State private var createInfinite = false
  @State private var createTemplate = PageTemplate.all[0].value
  @State private var actionSheet: ActionSheetRequest?
  @State private var menu: (entries: [MenuEntry], anchor: CGRect)?
  /// The row whose swipe already opened the menu (one menu per swipe).
  @State private var swiping: String?
  @State private var frames: [String: CGRect] = [:]
  @State private var error: String?
  @FocusState private var searchFocused: Bool

  private var sort: NotebookSort { NotebookSort(rawValue: sortRaw) ?? .updated }

  private var visible: [Hnote] {
    let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
    return model.hnotes
      .filter { section != .bookmarks || $0.isPinned }
      .filter { section != .search || $0.displayTitle.lowercased().contains(needle) }
      .sorted { a, b in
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
      screen
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(for: Route.self) { route in
          switch route {
          case .notebook(let id): NotebookScreen(hnoteId: id, app: model)
          case .settings: SettingsScreen()
          }
        }
    }
    .tint(Theme.accent)
  }

  private var screen: some View {
    VStack(spacing: 0) {
      header
      if section == .search { searchField }
      if section == .bookmarks {
        Text("bookmarks").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 18).padding(.bottom, 12)
      }
      list
      footer
    }
    .background(Theme.panel)
    .coordinateSpace(name: "screen")
    .onPreferenceChange(FrameKey.self) { frames = $0 }
    .overlay { if let menu { AnchoredMenu(entries: menu.entries, anchor: menu.anchor) { self.menu = nil } } }
    .ravenSheet(presented: creating) { createSheet }
    .ravenActionSheet($actionSheet)
    .alert("something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
      Button("ok", role: .cancel) {}
    } message: { Text(error ?? "") }
  }

  // MARK: Header (`.knowledge-file-tabs.is-full`)

  private var header: some View {
    HStack(spacing: 2) {
      Text(section == .files ? "handwritten" : section == .search ? "search" : "bookmarks")
        .font(Type.paneTitle).foregroundStyle(Theme.text).lineLimit(1)
        .padding(.leading, 8)
        .accessibilityIdentifier("pane-title")
        .accessibilityAddTraits(.isHeader)
      IconButton(icon: "files", pressed: section == .files, label: "files") { section = .files }
      IconButton(icon: "search", pressed: section == .search, label: "search handwritten notes") { section = .search; searchFocused = true }
      IconButton(icon: "bookmark", pressed: section == .bookmarks, label: "bookmarks") { section = .bookmarks }
      Spacer(minLength: 8)
      if section == .files {
        IconButton(icon: "file-plus-2", label: "+ new") { openCreate() }
          .accessibilityIdentifier("new-notebook-button")
        IconButton(icon: "arrow-down-a-z", label: "change sort order") {
          menu = (NotebookSort.allCases.map { option in
            MenuEntry(label: option.label, checked: option == sort) { sortRaw = option.rawValue }
          }, frames["sort"] ?? .zero)
        }
        .reportFrame("sort", in: "screen")
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 4)
  }

  /// `.knowledge-search` on the phone.
  private var searchField: some View {
    HStack(spacing: 6) {
      LucideIcon(name: "search", size: 15).foregroundStyle(Theme.muted)
      TextField("search handwritten notes", text: $query)
        .font(Type.row).foregroundStyle(Theme.text)
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .submitLabel(.search)
        .focused($searchFocused)
        .padding(.vertical, 10).padding(.leading, 4)
        .accessibilityLabel("search handwritten notes")
      if !query.isEmpty {
        Button { query = ""; searchFocused = true } label: {
          LucideIcon(name: "x", size: 14).foregroundStyle(Theme.muted).frame(width: 28, height: 28)
        }
        .buttonStyle(.raven)
        .accessibilityLabel("clear search")
      }
    }
    .padding(.horizontal, 8)
    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 6))
    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border))
    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 12)
  }

  // MARK: Rows (`.knowledge-file-scroll` / `.knowledge-file-row`)

  private var list: some View {
    ScrollView {
      LazyVStack(spacing: 1) {
        if visible.isEmpty {
          Text(emptyText)
            .font(Type.empty).foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 18)
            .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(visible) { hnote in row(hnote) }
      }
      .padding(.horizontal, 8).padding(.bottom, 24)
    }
    .scrollDismissesKeyboard(.immediately)
    .refreshable { await model.runSync(active: true) }
  }

  private var emptyText: String {
    switch section {
    case .bookmarks: return "bookmark a handwritten note to see it here."
    case .search: return "no handwritten notes match that search."
    case .files: return model.status.syncing && !model.hydrated ? "loading handwritten notes…" : "no handwritten notes yet. tap + to start one."
    }
  }

  /// A row opens on tap. Its actions open the way raven's rows do
  /// (mobile/raven/src/lib/longPress.ts): a steady press of 0.5 s — a real finger
  /// drifts a few points, which is fine; past ~10 pt the list's own scrolling
  /// takes the touch, the same slop as raven's — or a short swipe left (56 pt),
  /// the affordance people try first. Plain gestures, not a `Button`: a Button's
  /// own press recognizer outranks a `.gesture` long press (it never fires)
  /// and races a `.simultaneousGesture` one (the lift then also "taps" the
  /// row), and the raven style draws no press state anyway. The lift that
  /// ends a hold or swipe is not a tap, so the notebook never opens
  /// underneath the menu.
  private func row(_ hnote: Hnote) -> some View {
    HStack(spacing: 0) {
      HStack(spacing: 5) {
        if hnote.isPinned { LucideIcon(name: "bookmark", size: 11, filled: true) }
        Text(hnote.displayTitle).lineLimit(1).truncationMode(.tail)
      }
      .font(Type.row).foregroundStyle(Theme.text)
      .frame(minHeight: 30)
      .frame(maxWidth: .infinity, alignment: .leading)
      Text(shortDate(hnote.updatedAt)).font(Type.rowSmall).foregroundStyle(Theme.muted)
        .padding(.leading, 8).padding(.trailing, 8)
    }
    .padding(.leading, 12).padding(.trailing, 3)
    .frame(minHeight: 46)
    .background(RoundedRectangle(cornerRadius: Theme.radiusRow).fill(Color.clear))
    .contentShape(Rectangle())
    .onTapGesture { path.append(.notebook(hnote.id)) }
    .onLongPressGesture(minimumDuration: Self.holdSeconds, maximumDistance: Self.holdSlop) {
      openRowMenu(hnote, haptic: .medium)
    }
    .simultaneousGesture(
      DragGesture(minimumDistance: 12, coordinateSpace: .local)
        .onChanged { drag in
          let dx = drag.translation.width, dy = drag.translation.height
          guard swiping != hnote.id, dx <= -Self.swipeDistance, abs(dx) > abs(dy) else { return }
          swiping = hnote.id
          openRowMenu(hnote, haptic: .light)
        }
        .onEnded { _ in swiping = nil }
    )
    .reportFrame(hnote.id, in: "screen")
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(hnote.displayTitle)
    .accessibilityIdentifier("notebook-row")
    .accessibilityValue((hnote.isPinned ? "bookmarked, " : "") + (hnote.previewUrl == nil ? "no ink yet" : "has ink"))
  }

  /// longPress.ts: HOLD_MS 500, SLOP 10 (the scroll view's own hysteresis
  /// decides in practice), SWIPE 56.
  static let holdSeconds: TimeInterval = 0.5
  static let holdSlop: CGFloat = 20
  static let swipeDistance: CGFloat = 56

  private func openRowMenu(_ hnote: Hnote, haptic: UIImpactFeedbackGenerator.FeedbackStyle) {
    guard menu == nil else { return }
    UIImpactFeedbackGenerator(style: haptic).impactOccurred()
    menu = (rowActions(hnote), frames[hnote.id] ?? .zero)
  }

  private func rowActions(_ hnote: Hnote) -> [MenuEntry] {
    [
      MenuEntry(label: hnote.isPinned ? "remove bookmark" : "bookmark", icon: "bookmark") { toggleBookmark(hnote) },
      MenuEntry(label: "delete", icon: "trash-2", destructive: true, separatorBefore: true) {
        actionSheet = .confirmDestructive("delete notebook", "delete this handwritten note? this cannot be undone.", "delete") { delete(hnote) }
      },
    ]
  }

  private func shortDate(_ iso: String) -> String {
    guard let date = Timestamps.date(iso) else { return "" }
    return date.formatted(.dateTime.month(.abbreviated).day())
  }

  // MARK: Footer (`.knowledge-vault`)

  private var footer: some View {
    HStack(spacing: 9) {
      Text(Chrome.appName).font(Type.footer).foregroundStyle(Theme.text)
      Button { path.append(.settings) } label: {
        LucideIcon(name: "settings", size: 15).foregroundStyle(Theme.muted).frame(width: 44, height: 44)
      }
      .buttonStyle(.raven)
      .accessibilityLabel("settings")
      .accessibilityIdentifier("settings-button")
      Spacer()
      if AppConfig.isUITest {
        // UI tests read the sync outbox here (what the next push sends).
        Text("bookmarks \(model.outbox.bookmarks) · tombstones \(model.outbox.tombstones)")
          .font(Type.rowSmall).foregroundStyle(Theme.muted).lineLimit(1)
          .accessibilityIdentifier("outbox-readout")
      }
      SyncStatusView(status: model.status, lastPushAt: model.status.lastPushAt) { Task { await model.runSync(active: true) } }
    }
    .padding(.horizontal, 16)
    .frame(height: 48)
    .overlay(alignment: .top) {
      if model.status.syncing { SyncBar() } else { Rectangle().fill(Theme.border).frame(height: 1) }
    }
  }

  // MARK: Create sheet (HnotesTab's "new handwritten note")

  private func openCreate() {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    createInfinite = false
    creating = true
  }

  private var createSheet: some View {
    BottomSheet(title: "new handwritten note", onClose: { creating = false }) {
      SheetRow("infinite note", detail: "one canvas that grows as you write, instead of pages. this can't be changed later.", first: true) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        createInfinite.toggle()
      } trailing: { RavenToggle(on: createInfinite) }
        .accessibilityIdentifier("infinite-toggle")
        .accessibilityValue(createInfinite ? "on" : "off")
      SheetRow(createInfinite ? "canvas template" : "first page", detail: PageTemplate.all.first { $0.value == createTemplate }?.label) {
        actionSheet = ActionSheetRequest(title: createInfinite ? "canvas template" : "first page template", options: PageTemplate.all.map { template in
          SheetOption(text: template.label) { createTemplate = template.value }
        })
      }
      SheetRow(createInfinite ? "create infinite note" : "create notebook", primary: true) {
        create(layout: createInfinite ? .infinite : .pages, template: createTemplate)
      }
      .accessibilityIdentifier("create-button")
    }
  }

  // MARK: Mutations (unchanged from phase 1)

  private func create(layout: HnoteLayout, template: String) {
    do {
      let hnote = try model.repo.createHnote(layout: layout)
      try model.repo.createPage(hnote.id, template: template)
      model.changed()
      creating = false
      path.append(.notebook(hnote.id))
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

/// A page preview (or template-coloured placeholder) loaded off the main
/// thread from the blob store; the ?v= cache-buster is part of the identity so
/// a rewritten preview reloads.
struct BlobThumbnail: View {
  let url: String?
  let template: String?
  @State private var image: UIImage?

  var body: some View {
    ZStack {
      TemplateBackground(template: template)
      if let image {
        Image(uiImage: image).resizable().scaledToFit()
      }
    }
    .task(id: url) { await load() }
  }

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
