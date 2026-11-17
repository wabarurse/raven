import Combine
import Foundation

/// What the tab strip remembers between launches: the open notebooks in strip
/// order and which one is in front (`nil` = the library).
struct TabSnapshot: Codable, Equatable {
  var open: [String] = []
  var active: String?
}

/// Where a `TabSnapshot` lives. The app uses `UserDefaultsTabPersistence`;
/// tests inject `InMemoryTabPersistence`.
protocol TabPersistence {
  func load() -> TabSnapshot
  func save(_ snapshot: TabSnapshot)
  func clear()
}

/// Device-local, like the remembered infinite-canvas viewports: open tabs are
/// a property of this device's session, never synced.
struct UserDefaultsTabPersistence: TabPersistence {
  static let key = "ravenh.tabs"
  var defaults: UserDefaults = .standard

  func load() -> TabSnapshot {
    guard let data = defaults.data(forKey: Self.key), let snapshot = try? JSONDecoder().decode(TabSnapshot.self, from: data) else { return TabSnapshot() }
    return snapshot
  }

  func save(_ snapshot: TabSnapshot) {
    defaults.set(try? JSONEncoder().encode(snapshot), forKey: Self.key)
  }

  func clear() { defaults.removeObject(forKey: Self.key) }
}

final class InMemoryTabPersistence: TabPersistence {
  var stored = TabSnapshot()
  init(_ snapshot: TabSnapshot = TabSnapshot()) { stored = snapshot }
  func load() -> TabSnapshot { stored }
  func save(_ snapshot: TabSnapshot) { stored = snapshot }
  func clear() { stored = TabSnapshot() }
}

/// The open notebooks as tabs (GoodNotes' document tabs): an ordered set of
/// notebook ids plus the one in front. Views observe it (`@Published`); every
/// mutation persists, so a relaunch restores the strip and the front tab.
/// Pure state — it knows nothing about screens or the store; `prune` is fed
/// the ids that still exist by whoever observes the notebook list.
@MainActor
final class NotebookTabs: ObservableObject {
  @Published private(set) var open: [String]
  /// The notebook in front, or nil when the library is showing.
  @Published private(set) var active: String?
  private let persistence: TabPersistence

  init(persistence: TabPersistence = UserDefaultsTabPersistence()) {
    self.persistence = persistence
    let snapshot = persistence.load()
    var seen = Set<String>()
    open = snapshot.open.filter { seen.insert($0).inserted }
    active = snapshot.active.flatMap { snapshot.open.contains($0) ? $0 : nil }
  }

  var isShowingLibrary: Bool { active == nil }

  /// Open a notebook: focus its tab if it has one, else add a tab right after
  /// the front one (or at the end from the library) and focus it.
  func open(_ id: String) {
    if !open.contains(id) {
      if let active, let index = open.firstIndex(of: active) { open.insert(id, at: index + 1) } else { open.append(id) }
    }
    active = id
    persist()
  }

  func activate(_ id: String) {
    guard open.contains(id), active != id else { return }
    active = id
    persist()
  }

  /// Back to the library; the tabs stay open.
  func showLibrary() {
    guard active != nil else { return }
    active = nil
    persist()
  }

  /// Close a tab. Closing the front one brings its right neighbour forward
  /// (the left one when it was last); closing the only tab shows the library.
  func close(_ id: String) {
    guard let index = open.firstIndex(of: id) else { return }
    open.remove(at: index)
    if active == id { active = open.isEmpty ? nil : open[min(index, open.count - 1)] }
    persist()
  }

  /// Drop tabs whose notebook no longer exists (deleted here, or tombstoned by a sync).
  func prune(keeping existing: Set<String>) {
    let gone = open.filter { !existing.contains($0) }
    guard !gone.isEmpty else { return }
    for id in gone { close(id) }
  }

  /// Reorder: move the tab `id` to `index` in the strip.
  func move(_ id: String, to index: Int) {
    guard let from = open.firstIndex(of: id) else { return }
    open.remove(at: from)
    open.insert(id, at: max(0, min(index, open.count)))
    persist()
  }

  private func persist() { persistence.save(TabSnapshot(open: open, active: active)) }
}
