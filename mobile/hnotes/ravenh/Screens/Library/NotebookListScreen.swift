import SwiftUI

enum Route: Hashable {
  case settings
}

/// The Handwritten tab of the raven app (HnotesTab.svelte + HnoteList.svelte,
/// layout "full"): one header row — "handwritten", files / search / bookmarks,
/// then + new and sort — a GoodNotes-style grid of cards (page 1 as the cover,
/// bookmark flag, title, modified date, ⋯), the "ravenh" footer with the sync
/// pill. The ⋯, a long-press or a swipe left on a card opens bookmark / move
/// to trash; "+ new" opens the create sheet; pull down to sync now. A tapped
/// row opens in a tab (`NotebookTabs`, via the model). The files header's
/// trash icon ("trash (N)") opens the trash section: the same grid of trashed
/// notebooks with their deletion dates, restore and delete forever on each,
/// and empty trash in the header (`TrashModel`).
/// State and writes live in `LibraryModel` / `TrashModel`; this view lays out and forwards.
struct NotebookListScreen: View {
  @EnvironmentObject private var model: AppModel
  @ObservedObject var library: LibraryModel
  @ObservedObject var trash: TrashModel
  @State private var path: [Route] = []
  @State private var creating = false
  @State private var createInfinite = false
  @State private var createTemplate = PageTemplate.all[0].value
  @State private var actionSheet: ActionSheetRequest?
  @State private var menu: (entries: [MenuEntry], anchor: CGRect)?
  /// The row whose swipe already opened the menu (one menu per swipe).
  @State private var swiping: String?
  @State private var frames: [String: CGRect] = [:]
  /// The scan shown large (over the whole screen, header included).
  @State private var viewingScan: ScanItem?
  @FocusState private var searchFocused: Bool

  private var section: ListSection { library.section }
  private var sort: NotebookSort { library.sort }
  private var visible: [Hnote] { library.visible }

  var body: some View {
    NavigationStack(path: $path) {
      screen
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(for: Route.self) { route in
          switch route {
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
      if section == .bookmarks || section == .trash {
        Text(section == .trash ? "trash" : "bookmarks").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 18).padding(.bottom, 12)
      }
      list
      footer
    }
    .background(Theme.panel)
    .coordinateSpace(name: "screen")
    .onPreferenceChange(FrameKey.self) { frames = $0 }
    .overlay { if let menu { AnchoredMenu(entries: menu.entries, anchor: menu.anchor) { self.menu = nil } } }
    .overlay { if let viewingScan { ScanViewer(scans: model.scans, item: viewingScan, confirmDelete: confirmDeleteScan) { self.viewingScan = nil } } }
    // A scan deleted while it is open closes the viewer.
    .onChange(of: model.scans.items) { _, items in
      if let open = viewingScan, !items.contains(open) { viewingScan = nil }
    }
    .ravenSheet(presented: creating) { createSheet }
    .ravenActionSheet($actionSheet)
    .alert("something went wrong", isPresented: Binding(
      get: { library.error != nil || trash.error != nil },
      set: { if !$0 { library.error = nil; trash.error = nil } }
    )) {
      Button("ok", role: .cancel) {}
    } message: { Text(library.error ?? trash.error ?? "") }
  }

  // MARK: Header (`.knowledge-file-tabs.is-full`)

  private var header: some View {
    HStack(spacing: 2) {
      Text(headerTitle)
        .font(Type.paneTitle).foregroundStyle(Theme.text).lineLimit(1)
        .padding(.leading, 8)
        .accessibilityIdentifier("pane-title")
        .accessibilityAddTraits(.isHeader)
      if section == .trash {
        IconButton(icon: "arrow-left", label: "back to files") { library.section = .files }
      } else {
        IconButton(icon: "files", pressed: section == .files, label: "files") { library.section = .files }
        IconButton(icon: "search", pressed: section == .search, label: "search handwritten notes") { library.section = .search; searchFocused = true }
        IconButton(icon: "bookmark", pressed: section == .bookmarks, label: "bookmarks") { library.section = .bookmarks }
        IconButton(icon: "scan-line", pressed: section == .scans, label: "scanned pages") { library.section = .scans }
          .accessibilityIdentifier("scans-section-button")
      }
      Spacer(minLength: 8)
      if section == .trash, !trash.isEmpty {
        Button { confirmEmptyTrash() } label: {
          Text("empty trash").font(Type.row).foregroundStyle(Theme.destructive)
            .padding(.horizontal, 10).frame(height: 44)
        }
        .buttonStyle(.raven)
        .accessibilityIdentifier("empty-trash-button")
      }
      if section == .scans {
        Button { Task { await model.scans.scanNew() } } label: {
          Text(model.scans.busy ? "scanning…" : "scan").font(Type.row).foregroundStyle(Theme.accent)
            .padding(.horizontal, 10).frame(height: 44)
        }
        .buttonStyle(.raven)
        .ravenDisabled(model.scans.busy)
        .accessibilityLabel(model.scans.isSupported ? "scan pages" : "scan pages, not available on this device")
        .accessibilityIdentifier("scan-button")
      }
      if section == .files {
        IconButton(icon: "trash-2", label: "trash (\(trash.count))") { library.section = .trash }
          .accessibilityIdentifier("trash-button")
        IconButton(icon: "file-plus-2", label: "+ new") { openCreate() }
          .accessibilityIdentifier("new-notebook-button")
        IconButton(icon: "arrow-down-a-z", label: "change sort order") {
          menu = (NotebookSort.allCases.map { option in
            MenuEntry(label: option.label, checked: option == sort) { library.sort = option }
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
      TextField("search handwritten notes", text: $library.query)
        .font(Type.row).foregroundStyle(Theme.text)
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .submitLabel(.search)
        .focused($searchFocused)
        .padding(.vertical, 10).padding(.leading, 4)
        .accessibilityLabel("search handwritten notes")
      if !library.query.isEmpty {
        Button { library.query = ""; searchFocused = true } label: {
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

  // MARK: Cards (GoodNotes' document grid)

  @Environment(\.horizontalSizeClass) private var sizeClass
  /// Notebooks whose cover shows page 1's preview (not the placeholder) — the
  /// card's accessibility value, which UI tests read.
  @State private var coversShown: Set<String> = []

  /// As many ~170 pt columns as fit on iPad, ~140 pt on iPhone (two on a phone).
  private var columns: [GridItem] {
    sizeClass == .regular
      ? [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 28, alignment: .top)]
      : [GridItem(.adaptive(minimum: 140, maximum: 200), spacing: 18, alignment: .top)]
  }

  private var headerTitle: String {
    switch section {
    case .files: return "handwritten"
    case .search: return "search"
    case .trash: return "trash"
    case .bookmarks: return "bookmarks"
    case .scans: return "scanned pages"
    }
  }

  private func confirmDeleteScan(_ item: ScanItem) {
    actionSheet = .confirmDestructive(
      "delete scanned page", "delete this scan? pages already imported from it keep their copy. this cannot be undone.", "delete"
    ) { model.scans.delete(item) }
  }

  @ViewBuilder
  private var list: some View {
    if section == .scans {
      ScannedPagesView(scans: model.scans, open: { viewingScan = $0 }, confirmDelete: confirmDeleteScan)
    } else {
      notebookList
    }
  }

  private var notebookList: some View {
    ScrollView {
      if section == .trash ? trash.isEmpty : visible.isEmpty {
        Text(emptyText)
          .font(Type.empty).foregroundStyle(Theme.muted)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16).padding(.vertical, 18)
          .fixedSize(horizontal: false, vertical: true)
      }
      // Lazy: covers decode (off-main, through `ThumbnailProvider`) only as
      // cards scroll into view.
      // The trash is its own grid: one lazy grid switching between two
      // ForEach branches over the same ids keeps showing the old cards.
      if section == .trash {
        grid { ForEach(trash.items) { hnote in trashCard(hnote) } }.id("trash-grid")
      } else {
        grid { ForEach(visible) { hnote in card(hnote) } }.id("library-grid")
      }
    }
    .scrollDismissesKeyboard(.immediately)
    .refreshable { await model.runSync(active: true) }
  }

  private func grid<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    LazyVGrid(columns: columns, alignment: .leading, spacing: sizeClass == .regular ? 30 : 22, content: content)
      .padding(.horizontal, sizeClass == .regular ? 28 : 18).padding(.top, 8).padding(.bottom, 24)
  }

  private var emptyText: String { library.emptyText }

  /// One notebook: page 1 as the cover, title and date underneath, and a ⋯
  /// button that opens the row menu. The card opens on tap; its actions also
  /// open the way raven's rows do (the deleted Capacitor app's src/lib/longPress.ts): a
  /// steady press of 0.5 s — a real finger drifts a few points, which is
  /// fine; past ~10 pt the list's own scrolling takes the touch — or a short
  /// swipe left (56 pt). Plain gestures, not a `Button`: a Button's own press
  /// recognizer outranks a `.gesture` long press (it never fires) and races a
  /// `.simultaneousGesture` one (the lift then also "taps" the card). The
  /// lift that ends a hold or swipe is not a tap, so the notebook never opens
  /// underneath the menu. The ⋯ is a real Button BESIDE that gesture area
  /// (its own accessibility element), so tapping it never opens the notebook.
  private func card(_ hnote: Hnote) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      cover(hnote)
      HStack(alignment: .top, spacing: 0) {
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 4) {
            if hnote.isPinned { LucideIcon(name: "bookmark", size: 11, filled: true).foregroundStyle(Theme.accent) }
            Text(hnote.displayTitle).lineLimit(1).truncationMode(.tail)
          }
          .font(Type.row).foregroundStyle(Theme.text)
          Text(shortDate(hnote.updatedAt)).font(Type.rowSmall).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 2)
        Color.clear.frame(width: 34, height: 1) // the ⋯ sits here
      }
    }
    .contentShape(Rectangle())
    .onTapGesture { library.open(hnote) }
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
    .accessibilityValue(rowValue(hnote))
    .overlay(alignment: .bottomTrailing) { moreButton(hnote) }
  }

  /// "bookmarked, has ink, cover" — read by the UI tests.
  private func rowValue(_ hnote: Hnote) -> String {
    (hnote.isPinned ? "bookmarked, " : "")
      + (hnote.previewUrl == nil ? "no ink yet" : "has ink")
      + (coversShown.contains(hnote.id) ? ", cover" : ", placeholder")
  }

  /// Page 1 on its paper: the stored cover preview (follows page 1 — see
  /// `HnoteRepo.refreshCoverPreview`), or the first page's template until one exists.
  private func cover(_ hnote: Hnote) -> some View {
    BlobThumbnail(url: hnote.previewUrl, template: hnote.coverTemplate, maxPixel: 480) { shown in
      // Only real changes touch the state (a cached cover re-reports on every
      // scroll-in; re-rendering the grid for that would cost smoothness).
      guard shown != coversShown.contains(hnote.id) else { return }
      if shown { coversShown.insert(hnote.id) } else { coversShown.remove(hnote.id) }
    }
    .aspectRatio(CanvasConstants.pageAspectRatio, contentMode: .fit)
    .clipShape(RoundedRectangle(cornerRadius: 4))
    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.thumbBorder, lineWidth: 1))
    .shadow(color: Theme.shadow, radius: 4, y: 2)
  }

  /// The visible ⋯: the same menu (bookmark / delete) as the long-press and
  /// swipe, anchored at the button.
  private func moreButton(_ hnote: Hnote) -> some View {
    Button { openRowMenu(hnote, haptic: .light, anchor: "more-\(hnote.id)") } label: {
      LucideIcon(name: "ellipsis", size: 18).foregroundStyle(Theme.muted)
        .frame(width: 40, height: 40)
        .contentShape(Rectangle())
    }
    .buttonStyle(.raven)
    .offset(x: 8, y: 6)
    .reportFrame("more-\(hnote.id)", in: "screen")
    .accessibilityLabel("more actions for \(hnote.displayTitle)")
    .accessibilityIdentifier("notebook-row-more")
  }

  /// longPress.ts: HOLD_MS 500, SLOP 10 (the scroll view's own hysteresis
  /// decides in practice), SWIPE 56.
  static let holdSeconds: TimeInterval = 0.5
  static let holdSlop: CGFloat = 20
  static let swipeDistance: CGFloat = 56

  private func openRowMenu(_ hnote: Hnote, haptic: UIImpactFeedbackGenerator.FeedbackStyle, anchor: String? = nil) {
    guard menu == nil else { return }
    UIImpactFeedbackGenerator(style: haptic).impactOccurred()
    menu = (rowActions(hnote), frames[anchor ?? hnote.id] ?? frames[hnote.id] ?? .zero)
  }

  private func rowActions(_ hnote: Hnote) -> [MenuEntry] {
    [
      MenuEntry(label: hnote.isPinned ? "remove bookmark" : "bookmark", icon: "bookmark") { library.toggleBookmark(hnote) },
      MenuEntry(label: "move to trash", icon: "trash-2", destructive: true, separatorBefore: true) { library.moveToTrash(hnote) },
    ]
  }

  // MARK: Trash (raven's trash section)

  /// A trashed notebook: its cover, title and deletion date, then raven's two
  /// row buttons — restore (rotate-ccw) and delete forever (trash-2). It does
  /// not open: restore it first.
  private func trashCard(_ hnote: Hnote) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      cover(hnote)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hnote.displayTitle)
        .accessibilityIdentifier("trash-row")
        .accessibilityValue(TrashModel.deletedLabel(hnote))
      HStack(alignment: .top, spacing: 0) {
        VStack(alignment: .leading, spacing: 2) {
          Text(hnote.displayTitle).lineLimit(1).truncationMode(.tail)
            .font(Type.row).foregroundStyle(Theme.text)
          Text(TrashModel.deletedLabel(hnote)).font(Type.rowSmall).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 2)
        trashRowButton("rotate-ccw", label: "restore \(hnote.displayTitle)") {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          trash.restore(hnote)
        }
        .accessibilityIdentifier("trash-restore")
        trashRowButton("trash-2", label: "delete forever \(hnote.displayTitle)") { confirmDeleteForever(hnote) }
          .accessibilityIdentifier("trash-delete-forever")
      }
    }
    .opacity(0.92)
  }

  private func trashRowButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      LucideIcon(name: icon, size: 15).foregroundStyle(Theme.muted)
        .frame(width: 36, height: 40)
        .contentShape(Rectangle())
    }
    .buttonStyle(.raven)
    .accessibilityLabel(label)
  }

  private func confirmDeleteForever(_ hnote: Hnote) {
    actionSheet = .confirmDestructive(
      "delete forever", "delete \"\(hnote.displayTitle)\" forever? this cannot be undone.", "delete forever"
    ) { trash.deleteForever(hnote) }
  }

  private func confirmEmptyTrash() {
    let n = trash.count
    actionSheet = .confirmDestructive(
      "empty trash", "delete \(n) handwritten note\(n == 1 ? "" : "s") forever? this cannot be undone.", "empty trash"
    ) { trash.emptyTrash() }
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

  private func create(layout: HnoteLayout, template: String) {
    if library.create(layout: layout, template: template) { creating = false }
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
