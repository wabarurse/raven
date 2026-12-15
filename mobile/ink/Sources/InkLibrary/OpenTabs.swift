import Foundation
import InkCore

/// Where the open tabs are remembered between launches.
public protocol TabPersistence: AnyObject {
  func load() -> (open: [UUID], active: UUID?)
  func save(open: [UUID], active: UUID?)
}

public final class DefaultsTabPersistence: TabPersistence {
  private let defaults: UserDefaults
  private let key: String

  public init(defaults: UserDefaults = .standard, key: String = "ravenink.tabs.v1") {
    self.defaults = defaults
    self.key = key
  }

  public func load() -> (open: [UUID], active: UUID?) {
    guard let dict = defaults.dictionary(forKey: key) else { return ([], nil) }
    let open = (dict["open"] as? [String] ?? []).compactMap(UUID.init(uuidString:))
    return (open, (dict["active"] as? String).flatMap(UUID.init(uuidString:)))
  }

  public func save(open: [UUID], active: UUID?) {
    var dict: [String: Any] = ["open": open.map { $0.uuidString }]
    if let active { dict["active"] = active.uuidString }
    defaults.set(dict, forKey: key)
  }
}

/// The same in memory (tests, and a UI-test run that keeps nothing).
public final class MemoryTabPersistence: TabPersistence {
  public private(set) var open: [UUID] = []
  public private(set) var active: UUID?
  public init() {}
  public func load() -> (open: [UUID], active: UUID?) { (open, active) }
  public func save(open: [UUID], active: UUID?) { self.open = open; self.active = active }
}

public protocol OpenTabsObserver: AnyObject {
  func openTabsDidChange(_ tabs: OpenTabs)
}

/// The notebooks open as tabs, and which one is in front (nil: the library is). Opening a notebook adds its tab (at the end) or brings its
/// tab to the front; closing one brings its neighbour to the front, or the library when it was the last; the list is remembered between launches.
public final class OpenTabs {
  public private(set) var open: [UUID]
  /// The notebook in front; nil shows the library.
  public private(set) var active: UUID?
  public let observers = ObserverList<OpenTabsObserver>()
  private let persistence: TabPersistence

  public init(persistence: TabPersistence) {
    self.persistence = persistence
    let saved = persistence.load()
    var seen = Set<UUID>()
    open = saved.open.filter { seen.insert($0).inserted }
    active = saved.active.flatMap { open.contains($0) ? $0 : nil }
  }

  /// Adds the notebook's tab if it has none and brings it to the front.
  public func open(_ id: UUID) {
    if !open.contains(id) { open.append(id) }
    active = id
    changed()
  }

  /// Shows the library (the tabs stay).
  public func showLibrary() {
    guard active != nil else { return }
    active = nil
    changed()
  }

  public func close(_ id: UUID) {
    guard let at = open.firstIndex(of: id) else { return }
    open.remove(at: at)
    if active == id { active = open.isEmpty ? nil : open[min(at, open.count - 1)] }
    changed()
  }

  /// Drops the tabs of notebooks that are gone (deleted here or on another device).
  public func prune(keeping existing: Set<UUID>) {
    let kept = open.filter { existing.contains($0) }
    guard kept != open else { return }
    let at = active.flatMap { open.firstIndex(of: $0) }
    open = kept
    if let active, !kept.contains(active) { self.active = kept.isEmpty ? nil : kept[min(at ?? 0, kept.count - 1)] }
    changed()
  }

  private func changed() {
    persistence.save(open: open, active: active)
    observers.notify { $0.openTabsDidChange(self) }
  }
}
