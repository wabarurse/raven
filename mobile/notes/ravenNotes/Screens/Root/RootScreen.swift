import SwiftUI

enum Route: Hashable {
  case note(NoteRoute)
  case file(FileRoute)
}

/// The app's one navigation stack: the notes list, with a note pushed over
/// it. The system's own push and interactive swipe-back (nothing hand-rolled
/// to race), under raven's 48pt headers; the stock navigation bar is hidden.
struct RootScreen: View {
  @EnvironmentObject private var app: AppModel
  @StateObject private var list = NotesListModel()
  @State private var path: [Route] = []
  @State private var settings = false

  /// A cold start on a new phone has nothing local to show yet, and an empty
  /// list reads as "you have no notes": show the first pull instead, until it
  /// lands or fails (App.svelte `firstRun`).
  private var firstRun: Bool {
    app.sync.lastSyncedAt == nil && app.sync.status != .error && path.isEmpty && app.notes.isEmpty && !AppConfig.isUnitTestHost
  }

  var body: some View {
    NavigationStack(path: $path) {
      Group {
        if firstRun {
          FirstRunScreen(sync: app.sync)
        } else {
          NotesListScreen(list: list, onOpen: { path.append(.note($0)) }, onOpenFile: { path.append(.file($0)) }, onSettings: { settings = true })
        }
      }
      .toolbar(.hidden, for: .navigationBar)
      .navigationDestination(for: Route.self) { route in
        switch route {
        case .note(let note):
          NoteScreen(route: note, onNavigate: { path.append(.note($0)) }, onOpenFile: { path.append(.file(FileRoute(id: $0))) })
            .toolbar(.hidden, for: .navigationBar)
        case .file(let file):
          FileScreen(route: file)
            .toolbar(.hidden, for: .navigationBar)
        }
      }
    }
    .ravenSheet(presented: settings) { SettingsSheet { settings = false } }
    .alert("something went wrong", isPresented: Binding(get: { app.error != nil }, set: { if !$0 { app.error = nil } })) {
      Button("ok", role: .cancel) {}
    } message: { Text(app.error ?? "") }
  }
}

/// FirstRun.svelte: the first pull, with how far it has got.
struct FirstRunScreen: View {
  let sync: SyncSnapshot

  private var detail: String {
    if let progress = sync.progress, progress.total > 0 { return "\(progress.done) of \(progress.total)" }
    return sync.busy ? "fetching your notes…" : "connecting…"
  }

  var body: some View {
    VStack(spacing: 14) {
      LucideIcon(name: "notebook-pen", size: 34, strokeWidth: 1.6)
        .foregroundStyle(Theme.onAccent)
        .frame(width: 76, height: 76)
        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 18))
      Text("setting up your notes…").font(Type.firstRunTitle).foregroundStyle(Theme.text)
      Text(detail).font(Type.rowSmall).foregroundStyle(Theme.muted).accessibilityIdentifier("first-run-detail")
      SyncBar(ratio: NotesListScreen.ratio(sync), height: 3, track: Theme.hover)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .frame(width: 240)
    }
    .padding(32)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Theme.bg)
    .accessibilityIdentifier("first-run")
  }
}

/// The hidden navigation bar also switches the edge swipe-back off; turn it
/// back on whenever there is a screen to go back to.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
  override open func viewDidLoad() {
    super.viewDidLoad()
    interactivePopGestureRecognizer?.delegate = self
  }

  public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    viewControllers.count > 1
  }
}
