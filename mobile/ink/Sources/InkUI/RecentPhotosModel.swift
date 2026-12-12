#if canImport(UIKit)
import UIKit
import Photos
import Combine
import InkCore

/// What the image tool's popover shows: the provider's state in a form SwiftUI observes (the thumbnails decoded to `UIImage` once, here, not
/// in every redraw). The logic (prefetch without asking, the prompt at the first open, denied, limited, reloads) is `RecentPhotosProvider`'s.
@MainActor
public final class RecentPhotosModel: ObservableObject {
  public struct Item: Identifiable, Equatable {
    public let id: String
    public let thumbnail: UIImage
    public static func == (a: Item, b: Item) -> Bool { a.id == b.id }
  }

  @Published public private(set) var access: PhotoAccess
  @Published public private(set) var items: [Item] = []
  @Published public private(set) var loading = false
  public static let count = RecentPhotosProvider.count
  public static let thumbnailSide = CGFloat(RecentPhotosProvider.thumbnailSide)

  private let provider: RecentPhotosProvider

  init(source: PhotoLibrarySource) {
    provider = RecentPhotosProvider(source: source)
    access = provider.access
    provider.onChange = { [weak self] in self?.sync() }
  }

  /// When a notebook opens: the strip is filled if the library may be read already; never a prompt.
  public func prefetch() { provider.prefetch() }

  /// When the image tool opens: the first time it asks for access.
  public func prepareForPicker() { provider.prepareForPicker() }

  public func manageLimitedSelection() { provider.manageLimitedSelection() }

  func imageData(for id: String, _ done: @escaping (Data?) -> Void) {
    guard let photo = provider.recents.first(where: { $0.id == id }) else { return done(nil) }
    provider.imageData(for: photo, done)
  }

  private func sync() {
    access = provider.access
    loading = provider.loading
    items = provider.recents.compactMap { photo in UIImage(data: photo.thumbnail).map { Item(id: photo.id, thumbnail: $0) } }
  }
}

/// PhotoKit: the newest images by creation date, thumbnails through the caching image manager (network access allowed for iCloud-only
/// originals). The library is read only after access was granted; nothing here prompts except `requestAccess`. Every PhotoKit call (the change
/// observer's registration, the fetches, the image requests) runs on a serial queue: the first read of the library cost 43-47 ms on the main
/// thread at notebook open (measured on the simulator); now the main thread only reads the authorization status. Completions come on main.
final class PhotoKitSource: NSObject, PhotoLibrarySource, PHPhotoLibraryChangeObserver {
  var onChange: (() -> Void)?
  private let queue = DispatchQueue(label: "ink.photos", qos: .userInitiated)
  /// Made and used on `queue` only.
  private lazy var manager = PHCachingImageManager()
  private var registered = false

  var access: PhotoAccess { Self.map(PHPhotoLibrary.authorizationStatus(for: .readWrite)) }

  func requestAccess(_ done: @escaping (PhotoAccess) -> Void) {
    PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
      DispatchQueue.main.async { done(Self.map(status)) }
    }
  }

  func recentIdentifiers(limit: Int, _ done: @escaping ([String]) -> Void) {
    queue.async { [weak self] in
      guard let self, self.access.canRead else { return DispatchQueue.main.async { done([]) } }
      self.registerIfNeeded()
      let options = PHFetchOptions()
      options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
      options.fetchLimit = limit
      var ids: [String] = []
      PHAsset.fetchAssets(with: .image, options: options).enumerateObjects { asset, _, _ in ids.append(asset.localIdentifier) }
      DispatchQueue.main.async { done(ids) }
    }
  }

  func thumbnail(for id: String, side: Double, _ done: @escaping (Data?) -> Void) {
    let scale = UITraitCollection.current.displayScale > 0 ? UITraitCollection.current.displayScale : 2
    queue.async { [weak self] in
      guard let self, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
        return DispatchQueue.main.async { done(nil) }
      }
      let options = PHImageRequestOptions()
      options.deliveryMode = .highQualityFormat
      options.resizeMode = .fast
      options.isNetworkAccessAllowed = true
      self.manager.requestImage(for: asset, targetSize: CGSize(width: side * scale, height: side * scale), contentMode: .aspectFill, options: options) { image, _ in
        let data = image?.jpegData(compressionQuality: 0.85)
        DispatchQueue.main.async { done(data) }
      }
    }
  }

  func imageData(for id: String, _ done: @escaping (Data?) -> Void) {
    queue.async { [weak self] in
      guard let self, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
        return DispatchQueue.main.async { done(nil) }
      }
      let options = PHImageRequestOptions()
      options.deliveryMode = .highQualityFormat
      options.isNetworkAccessAllowed = true
      options.version = .current
      self.manager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in DispatchQueue.main.async { done(data) } }
    }
  }

  func manageLimitedSelection() {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard var top = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController else { return }
    while let presented = top.presentedViewController { top = presented }
    PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
  }

  func photoLibraryDidChange(_ changeInstance: PHChange) {
    DispatchQueue.main.async { self.onChange?() }
  }

  /// On `queue`.
  private func registerIfNeeded() {
    guard !registered else { return }
    registered = true
    PHPhotoLibrary.shared().register(self)
  }

  private static func map(_ status: PHAuthorizationStatus) -> PhotoAccess {
    switch status {
    case .authorized: return .authorized
    case .limited: return .limited
    case .notDetermined: return .notDetermined
    default: return .denied
    }
  }
}

/// A library made by the app for UI tests (the system's prompt and the photo picker cannot be driven): `-RAVENINK_FAKE_PHOTOS 1` (access
/// granted), `limited`, `denied`, or `ask` (never asked: it grants when the tool first opens). Its photos are the generated pictures of
/// `GeneratedImage` (four quadrants), newest first.
final class FakePhotoSource: PhotoLibrarySource {
  var onChange: (() -> Void)?
  private(set) var access: PhotoAccess
  private let granting: PhotoAccess
  private let count: Int

  init(mode: String, count: Int = 8) {
    self.count = count
    switch mode {
    case "limited": access = .limited; granting = .limited
    case "denied": access = .denied; granting = .denied
    case "ask": access = .notDetermined; granting = .authorized
    default: access = .authorized; granting = .authorized
    }
  }

  func requestAccess(_ done: @escaping (PhotoAccess) -> Void) {
    access = granting
    DispatchQueue.main.async { done(self.granting) }
  }

  func recentIdentifiers(limit: Int, _ done: @escaping ([String]) -> Void) {
    let ids = access.canRead ? (0..<min(count, limit)).map { "fake-\($0)" } : []
    DispatchQueue.main.async { done(ids) }
  }

  private func seed(_ id: String) -> Int { 100 + (Int(id.dropFirst(5)) ?? 0) }

  func thumbnail(for id: String, side: Double, _ done: @escaping (Data?) -> Void) {
    let data = GeneratedImage.png(width: 96, height: 72, seed: seed(id))
    DispatchQueue.main.async { done(data) }
  }

  func imageData(for id: String, _ done: @escaping (Data?) -> Void) {
    let data = GeneratedImage.png(width: 1200, height: 800, seed: seed(id))
    DispatchQueue.main.async { done(data) }
  }
}
#endif
