import SwiftUI

/// The window: the tab strip (once a notebook is open) over whatever is in
/// front — the library, or the front tab's notebook. Only the front
/// notebook's `NotebookScreen` is alive: switching tabs tears the old one
/// down (`leave()` flushes its ink) and builds the next with a fresh model
/// (`.id(hnoteId)`), so background tabs cost nothing but a title.
struct RootScreen: View {
  @EnvironmentObject private var app: AppModel
  @ObservedObject var tabs: NotebookTabs
  @StateObject private var library: LibraryModel

  init(app: AppModel, tabs: NotebookTabs) {
    self.tabs = tabs
    _library = StateObject(wrappedValue: LibraryModel(app: app, tabs: tabs))
  }

  var body: some View {
    VStack(spacing: 0) {
      if !tabs.open.isEmpty {
        NotebookTabStrip(tabs: tabs, title: title, frontColor: tabs.isShowingLibrary ? Theme.panel : Theme.bg)
      }
      Group {
        if let id = tabs.active {
          NotebookScreen(hnoteId: id, app: app, onBack: { tabs.showLibrary() })
            .id(id)
        } else {
          NotebookListScreen(library: library)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(Theme.canvas.ignoresSafeArea())
    // A tab whose notebook is gone (deleted here, or by a sync) closes.
    .onAppear { tabs.prune(keeping: Set(app.hnotes.map(\.id))) }
    .onChange(of: app.hnotes.map(\.id)) { _, ids in tabs.prune(keeping: Set(ids)) }
  }

  private func title(_ id: String) -> String {
    app.hnotes.first { $0.id == id }?.displayTitle ?? "untitled"
  }
}
