import Combine
import Foundation

/// The scanned-pages pool as the screens see it: the store, the scanner, and
/// the two actions on them — scan (open the scanner and add what it returns)
/// and delete. The library's "scanned pages" section and the notebook's
/// import sheet share this one object (`AppModel.scans`).
@MainActor
final class ScansModel: ObservableObject {
  let store: ScanStore
  let source: ScanSource
  /// True while the scanner is open or its pages are being stored.
  @Published private(set) var busy = false
  /// The last thing the user should read: no camera here, a failed scan or write.
  @Published var notice: String?

  private var subscription: AnyCancellable?

  init(store: ScanStore, source: ScanSource) {
    self.store = store
    self.source = source
    subscription = store.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
  }

  /// Newest session first.
  var items: [ScanItem] { store.items }
  var isSupported: Bool { source.isSupported }

  static let unsupportedNotice = "this device can't scan documents: it has no camera."

  /// Opens the scanner and stores what it returns. Returns the new scans in
  /// page order (empty on cancel, on no camera, or on failure — then `notice` says why).
  @discardableResult
  func scanNew() async -> [ScanItem] {
    guard !busy else { return [] }
    notice = nil
    guard source.isSupported else { notice = Self.unsupportedNotice; return [] }
    busy = true
    defer { busy = false }
    do {
      let pages = try await source.scan()
      return try await store.add(pages)
    } catch {
      notice = "scan failed — \(error.localizedDescription)"
      return []
    }
  }

  func delete(_ item: ScanItem) {
    do { try store.delete(item.id) } catch { notice = "could not delete this scan." }
  }
}
