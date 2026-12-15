#if canImport(UIKit)
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import InkCore
import InkRender

/// Puts pictures on pages: from the photo picker (`PHPickerViewController`, which needs no Photos permission: the system shows the library
/// and hands over only what the user picks), from the pasteboard (a picture copied in another app), or, in a test run, a generated one.
///
/// Whatever the source, a picture takes the same road: its bytes are measured and, when it is bigger than 4096 pixels, shrunk
/// (`ImageImporter`), stored in the notebook's asset files by hash, all on a background queue; then, on the main queue, the selection controller
/// places it at the middle of the view, on the page under the middle, as the new selection (one undo step, "image"). The main thread only
/// does the placing.
final class ImageInsertionController: NSObject, PHPickerViewControllerDelegate {
  /// What the controller needs of the screen.
  protocol Host: AnyObject {
    /// The notebook point at the middle of the view.
    var insertionCentre: Vec2 { get }
    func insertionPresent(_ controller: UIViewController)
    /// Something changed that the screen shows (the readout, the toolbar).
    func insertionDidChange()
    /// The tool the user draws with, so a freshly inserted image can be moved and resized at once: the lasso.
    func insertionSelectLasso()
  }

  private let selection: SelectionController
  private let assets: AssetStore
  private let options: InkLaunchOptions
  private weak var host: Host?
  private let queue = DispatchQueue(label: "ink.image-import", qos: .userInitiated)
  /// What the last insert cost (the HUD and the readout) and how many there were.
  private(set) var lastImportMs = 0.0
  private(set) var imported = 0
  private(set) var failures = 0
  private(set) var lastFailure: String?
  private var generated = 0
  /// Takes a picture that is to be a PAGE (the new-page menu's "Image"): its bytes, as the source gave them. Set by the view controller.
  var pageHandler: ((Data) -> Void)?
  /// The system picker that is up was opened for a page, not for a picture on the page.
  private var pickingForPage = false
  /// The image tool's strip of the newest photos (the real library, or a generated one in a UI test).
  let photos: RecentPhotosModel

  init(selection: SelectionController, assets: AssetStore, options: InkLaunchOptions, host: Host) {
    self.selection = selection
    self.assets = assets
    self.options = options
    self.host = host
    let source: PhotoLibrarySource = options.fakePhotos.map { FakePhotoSource(mode: $0) } ?? PhotoKitSource()
    photos = RecentPhotosModel(source: source)
    super.init()
    // A picture another app copied, pasted from the selection's menu.
    selection.pasteImage = { [weak self] data, point in self?.insert(data, at: point) }
  }

  // MARK: Sources

  /// The toolbar's "image" button opens the image tool's popover (the newest photos and the gallery), except in a run that inserts generated pictures.
  var opensTool: Bool { options.testImageSize == nil }

  /// A recent photo of the strip: inserted like a picked one, or (`asPage`) made a page of its own.
  func insertRecent(id: String, asPage: Bool = false) {
    photos.imageData(for: id) { [weak self] data in
      guard let data else { self?.fail("the photo could not be loaded"); return }
      self?.deliver(data, asPage: asPage)
    }
  }

  /// A picture from any source goes on a page or becomes one.
  private func deliver(_ data: Data, asPage: Bool) {
    if asPage { pageHandler?(data) } else { insert(data, at: nil) }
  }

  /// "gallery": the system's photo picker (any photo; no Photos permission), or a generated picture when a test run says so.
  func present(asPage: Bool = false) {
    if let size = options.testImageSize {
      generated += 1
      let seed = generated, queue = queue
      queue.async { [weak self] in
        guard let data = GeneratedImage.png(width: size.width, height: size.height, seed: seed) else { return }
        DispatchQueue.main.async { self?.deliver(data, asPage: asPage) }
      }
      return
    }
    pickingForPage = asPage
    var configuration = PHPickerConfiguration()
    configuration.filter = .images
    configuration.selectionLimit = 1
    configuration.preferredAssetRepresentationMode = .current
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = self
    host?.insertionPresent(picker)
  }

  /// A picture on the system pasteboard, at the middle of the view (the Debug menu's and a keyboard shortcut's entry; the menu's "paste"
  /// reaches `insert` through the selection controller).
  func pasteFromPasteboard() {
    guard let data = SystemClipboard().readImageData() else { return }
    insert(data, at: nil)
  }

  // MARK: PHPickerViewControllerDelegate

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    let asPage = pickingForPage
    pickingForPage = false
    guard let provider = results.first?.itemProvider, provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return }
    // The file as the library has it (HEIC, JPEG, PNG), not a re-encoded UIImage.
    provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, error in
      DispatchQueue.main.async {
        guard let data else { self?.fail("the picture could not be loaded: \(error?.localizedDescription ?? "no data")"); return }
        self?.deliver(data, asPage: asPage)
      }
    }
  }

  // MARK: Inserting

  /// Imports `data` off the main thread, then places it at `point` (a notebook point; the middle of the view when nil).
  func insert(_ data: Data, at point: Vec2?) {
    let assets = assets
    queue.async { [weak self] in
      let started = ProcessInfo.processInfo.systemUptime
      do {
        let prepared = try ImageImporter.prepare(data)
        let asset = try assets.put(prepared.data)
        let ms = (ProcessInfo.processInfo.systemUptime - started) * 1000
        DispatchQueue.main.async { self?.place(asset: asset, width: prepared.pixelWidth, height: prepared.pixelHeight, at: point, importMs: ms) }
      } catch {
        DispatchQueue.main.async { self?.fail("\(error)") }
      }
    }
  }

  private func place(asset: AssetID, width: Int, height: Int, at point: Vec2?, importMs: Double) {
    guard let host else { return }
    let at = point ?? host.insertionCentre
    guard selection.insertImage(asset: asset, pixelWidth: width, pixelHeight: height, centredAt: at) else { fail("no page to put the picture on"); return }
    lastImportMs = importMs
    imported += 1
    // The new image is selected: the lasso is the tool that can move and resize it.
    host.insertionSelectLasso()
    host.insertionDidChange()
  }

  private func fail(_ why: String) {
    failures += 1
    lastFailure = why
    host?.insertionDidChange()
  }
}
#endif
