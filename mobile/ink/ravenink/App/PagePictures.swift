import Foundation
import Network
import InkCore
import InkLibrary
import InkRender

/// The page pictures' outside things (the engine's renderer, what the owner is doing, the device's state), and the one place that builds the service.
/// The sync coordinator tells the service after each push; nothing else in the app knows of pictures, and there is no setting and no screen for them.

/// `PageRendering` on the preview service's renderer.
struct PreviewPageRenderer: PageRendering {
  let previews: PreviewService
  func renderPicture(notebook package: URL, page: PageID) async -> Data? { await previews.pagePicture(notebook: package, page: page) }
}

/// When the owner last did something in the open notebook (a stroke, a move of the page, an undo). Nothing is drawn for the server until it was a while ago:
/// the GPU and the main thread are the owner's while he writes. Thread safe: the conditions are asked from a background queue.
final class WritingActivity: CommandStackObserver, CameraObserver {
  /// How long the notebook must have been still.
  static let quietPeriod: TimeInterval = 6
  private let lock = NSLock()
  private var last = Date.distantPast

  func touch() { lock.lock(); last = Date(); lock.unlock() }

  func commandStackDidChange(_ stack: CommandStack) { touch() }
  func cameraDidChange(_ source: CameraSource) { touch() }

  var isQuiet: Bool { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(last) >= Self.quietPeriod }
}

/// `PictureConditions` from the device: a fresh push's pictures wait for a quiet notebook; the slow fill-up of the old library also waits for Wi-Fi (not
/// cellular, not a hotspot, not Low Data Mode), no Low Power Mode and a cool device; nothing at all on a hot one; the ask's own request goes at once.
final class DeviceConditions: PictureConditions {
  private let activity: WritingActivity
  private let monitor = NWPathMonitor()
  private let lock = NSLock()
  private var onWiFi = false

  init(activity: WritingActivity) {
    self.activity = activity
    monitor.pathUpdateHandler = { [weak self] path in
      guard let self else { return }
      let ok = path.status == .satisfied && !path.isExpensive && !path.isConstrained && !path.usesInterfaceType(.cellular)
      lock.lock(); onWiFi = ok; lock.unlock()
    }
    monitor.start(queue: DispatchQueue(label: "ink.pictures.path", qos: .background))
  }

  deinit { monitor.cancel() }

  func allows(_ priority: PicturePriority) -> Bool {
    let thermal = ProcessInfo.processInfo.thermalState
    if thermal == .serious || thermal == .critical { return false }
    switch priority {
    case .requested: return true
    case .afterPush: return activity.isQuiet
    case .backfill:
      lock.lock(); let wifi = onWiFi; lock.unlock()
      return activity.isQuiet && wifi && thermal == .nominal && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }
  }
}
