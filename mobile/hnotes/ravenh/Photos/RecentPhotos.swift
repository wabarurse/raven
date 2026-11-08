import Combine
import Photos
import UIKit

/// What the app may read from the photo library.
enum PhotoAccess: Equatable {
  /// Never asked: the image tool asks the first time it opens.
  case notDetermined
  case authorized
  /// "Selected photos": the recents come from the user's selection.
  case limited
  /// Denied or restricted: only the system gallery (PHPicker needs no permission).
  case denied

  var canRead: Bool { self == .authorized || self == .limited }
}

/// The photo library as the image tool sees it (strategy, injectable: PhotoKit
/// on device, a fake in tests).
@MainActor
protocol PhotoLibrarySource: AnyObject {
  var access: PhotoAccess { get }
  func requestAccess() async -> PhotoAccess
  /// Newest first, at most `limit` asset identifiers.
  func recentIdentifiers(limit: Int) -> [String]
  func thumbnail(for id: String, side: CGFloat) async -> UIImage?
  /// The full image, as data `NotebookModel.addImage(data:)` accepts.
  func imageData(for id: String) async -> Data?
  /// Called when the library (or the limited selection) changes.
  var onChange: (() -> Void)? { get set }
  /// Limited access: let the user pick which photos the app sees.
  func manageLimitedSelection()
}

extension PhotoLibrarySource {
  func manageLimitedSelection() {}
}

/// One of the recent photos, its thumbnail already decoded.
struct RecentPhoto: Identifiable, Equatable {
  let id: String
  let thumbnail: UIImage
}

/// The image tool's "3 most recent photos": prefetched when a notebook opens
/// (if access was already granted) so the strip is filled the moment the tool
/// opens; asks for access on the tool's first open; refreshes when the library
/// changes. Denied → no recents, the gallery button only.
@MainActor
final class RecentPhotosProvider: ObservableObject {
  static let count = 3
  /// Thumbnail side in points (decoded at the screen scale by the source).
  static let thumbnailSide: CGFloat = 96

  @Published private(set) var access: PhotoAccess
  @Published private(set) var recents: [RecentPhoto] = []
  @Published private(set) var loading = false

  private let source: PhotoLibrarySource
  private var loadTask: Task<Void, Never>?
  private var loadedIds: [String] = []

  init(source: PhotoLibrarySource) {
    self.source = source
    access = source.access
    source.onChange = { [weak self] in self?.reload(force: true) }
  }

  /// When a notebook opens: load the thumbnails if we may, never prompt.
  func prefetch() {
    access = source.access
    guard access.canRead else { return }
    reload(force: false)
  }

  /// When the image tool opens: ask the first time, then load.
  func prepareForPicker() async {
    access = source.access
    if access == .notDetermined {
      access = await source.requestAccess()
    }
    guard access.canRead else { recents = []; return }
    reload(force: false)
    await loadTask?.value
  }

  func imageData(for photo: RecentPhoto) async -> Data? {
    await source.imageData(for: photo.id)
  }

  /// Limited access: the system's "select more photos" sheet (the change
  /// observer reloads the strip afterwards).
  func manageLimitedSelection() { source.manageLimitedSelection() }

  private func reload(force: Bool) {
    access = source.access
    guard access.canRead else { recents = []; loadedIds = []; return }
    let ids = source.recentIdentifiers(limit: Self.count)
    guard force || ids != loadedIds || recents.count != ids.count else { return }
    loadTask?.cancel()
    loading = true
    loadTask = Task { [weak self, source] in
      // All three at once: the strip appears together, not one by one.
      let images = await withTaskGroup(of: (Int, UIImage?).self) { group in
        for (index, id) in ids.enumerated() {
          group.addTask { @MainActor in (index, await source.thumbnail(for: id, side: Self.thumbnailSide)) }
        }
        var out = [UIImage?](repeating: nil, count: ids.count)
        for await (index, image) in group { out[index] = image }
        return out
      }
      guard let self, !Task.isCancelled else { return }
      self.recents = zip(ids, images).compactMap { id, image in image.map { RecentPhoto(id: id, thumbnail: $0) } }
      self.loadedIds = ids
      self.loading = false
    }
  }
}

/// PhotoKit: newest images by creation date, thumbnails through the caching
/// image manager (network access allowed for iCloud-only originals).
@MainActor
final class PhotoKitSource: NSObject, PhotoLibrarySource, PHPhotoLibraryChangeObserver {
  var onChange: (() -> Void)?
  private let manager = PHCachingImageManager()
  private var registered = false

  var access: PhotoAccess { Self.map(PHPhotoLibrary.authorizationStatus(for: .readWrite)) }

  func requestAccess() async -> PhotoAccess {
    let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    registerIfNeeded()
    return Self.map(status)
  }

  func recentIdentifiers(limit: Int) -> [String] {
    guard access.canRead else { return [] }
    registerIfNeeded()
    let options = PHFetchOptions()
    options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
    options.fetchLimit = limit
    let result = PHAsset.fetchAssets(with: .image, options: options)
    var ids: [String] = []
    result.enumerateObjects { asset, _, _ in ids.append(asset.localIdentifier) }
    return ids
  }

  func thumbnail(for id: String, side: CGFloat) async -> UIImage? {
    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
    let scale = UIScreen.main.scale
    let options = PHImageRequestOptions()
    options.deliveryMode = .highQualityFormat
    options.resizeMode = .fast
    options.isNetworkAccessAllowed = true
    return await withCheckedContinuation { continuation in
      manager.requestImage(
        for: asset, targetSize: CGSize(width: side * scale, height: side * scale), contentMode: .aspectFill, options: options
      ) { image, _ in continuation.resume(returning: image) }
    }
  }

  func imageData(for id: String) async -> Data? {
    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
    let options = PHImageRequestOptions()
    options.deliveryMode = .highQualityFormat
    options.isNetworkAccessAllowed = true
    options.version = .current
    return await withCheckedContinuation { continuation in
      manager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
        continuation.resume(returning: data)
      }
    }
  }

  func manageLimitedSelection() {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard var top = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController else { return }
    while let presented = top.presentedViewController { top = presented }
    PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
  }

  nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
    Task { @MainActor in self.onChange?() }
  }

  private func registerIfNeeded() {
    guard !registered, access.canRead else { return }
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

/// UI-test stand-in (`-RAVENH_FAKE_PHOTOS 1|limited|denied`): three solid
/// colour "photos", no permission prompt, nothing leaves the app.
@MainActor
final class GeneratedPhotoSource: PhotoLibrarySource {
  var onChange: (() -> Void)?
  private(set) var access: PhotoAccess
  private let colors: [UIColor] = [.systemTeal, .systemOrange, .systemPink, .systemGreen]

  init(access: PhotoAccess) { self.access = access }

  func requestAccess() async -> PhotoAccess { access }

  func recentIdentifiers(limit: Int) -> [String] {
    access.canRead ? Array(colors.indices.prefix(access == .limited ? 1 : limit)).map { "generated-\($0)" } : []
  }

  func thumbnail(for id: String, side: CGFloat) async -> UIImage? { image(id, CGSize(width: side, height: side)) }

  func imageData(for id: String) async -> Data? { image(id, CGSize(width: 400, height: 300))?.pngData() }

  private func image(_ id: String, _ size: CGSize) -> UIImage? {
    guard let index = Int(id.replacingOccurrences(of: "generated-", with: "")), colors.indices.contains(index) else { return nil }
    return UIGraphicsImageRenderer(size: size).image { ctx in
      colors[index].setFill()
      ctx.fill(CGRect(origin: .zero, size: size))
    }
  }
}

extension RecentPhotosProvider {
  /// The app's provider: PhotoKit, or the generated stand-in under UI tests.
  static func makeDefault() -> RecentPhotosProvider {
    if AppConfig.isUITest, let fake = UserDefaults.standard.string(forKey: "RAVENH_FAKE_PHOTOS") {
      let access: PhotoAccess = fake == "denied" ? .denied : fake == "limited" ? .limited : .authorized
      return RecentPhotosProvider(source: GeneratedPhotoSource(access: access))
    }
    return RecentPhotosProvider(source: PhotoKitSource())
  }
}
