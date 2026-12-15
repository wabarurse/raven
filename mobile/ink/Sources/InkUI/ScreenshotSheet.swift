#if canImport(UIKit)
import UIKit
import InkCore
import InkRender

/// The work behind a screenshot that is not needed to SHOW it: the PNG, encoded and written to a temporary file on a utility queue as soon
/// as the preview is up, so Copy has its bytes and Share has its file by the time the user taps (and, if they tap sooner, the share
/// sheet's item waits for it on the sheet's own thread, never on the main one).
final class ScreenshotJob {
  private let group = DispatchGroup()
  private let lock = NSLock()
  private var png: Data?
  private var url: URL?
  /// Milliseconds the encode and the write took (the readout and the numbers a review prints).
  private(set) var encodeMs = 0.0
  private(set) var writeMs = 0.0

  init(_ image: NotebookRenderer.RenderedImage) {
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      defer { group.leave() }
      let t0 = CACurrentMediaTime()
      let data = PNGEncoder.encode(image)
      let t1 = CACurrentMediaTime()
      var file: URL?
      if let data {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("ravenink-selection-\(UUID().uuidString).png")
        if (try? data.write(to: target, options: .atomic)) != nil { file = target }
      }
      let t2 = CACurrentMediaTime()
      lock.lock()
      png = data
      url = file
      encodeMs = (t1 - t0) * 1000
      writeMs = (t2 - t1) * 1000
      lock.unlock()
    }
  }

  /// Blocks until the PNG is encoded and written (off the main thread only).
  func waitForFile() -> URL? {
    group.wait()
    lock.lock(); defer { lock.unlock() }
    return url
  }

  /// Runs `body` on the main queue with the PNG once it is ready (at once if it is).
  func whenReady(_ body: @escaping (Data?) -> Void) {
    group.notify(queue: .main) { [self] in
      lock.lock(); let data = png; lock.unlock()
      body(data)
    }
  }
}

/// What the share sheet is given: a placeholder picture at once (the sheet opens without waiting for anything) and, when an activity asks for
/// the item, the written file (the system asks on a secondary thread, so waiting for the job there costs the main thread nothing). Copy and
/// Save Image get the PICTURE itself, not the file's address (a copied file URL is a link, not an image any paste can take).
final class ScreenshotShareItem: UIActivityItemProvider, @unchecked Sendable {
  private let job: ScreenshotJob
  private let picture: UIImage

  init(job: ScreenshotJob, placeholder: UIImage) {
    self.job = job
    picture = placeholder
    super.init(placeholderItem: placeholder)
  }

  /// The activities that want an image, whatever the file would do for them.
  static func wantsImage(_ type: UIActivity.ActivityType?) -> Bool { type == .copyToPasteboard || type == .saveToCameraRoll }

  override var item: Any {
    if Self.wantsImage(activityType) { return picture }
    return job.waitForFile() ?? picture
  }
}

/// The screenshot sheet, as Goodnotes shows it: a native form sheet (a page sheet on an iPhone) over the page, with a standard navigation bar
/// (Cancel on the left, the title "Screenshot", a share button on the right) on a light grey body with the picture aspect-fit and centred. It
/// shows the picture as it is rendered; nothing waits for an encoder. Cancel only takes the sheet down (the lasso selection is untouched); Share
/// opens the system share sheet (Copy, Save Image, AirDrop, ...) from the share button, with the picture's file, and a share that completes
/// takes the screenshot sheet down too, one that is cancelled leaves it.
final class ScreenshotViewController: UIViewController, UIAdaptivePresentationControllerDelegate {
  /// The sheet is gone (Cancel, a completed share, a swipe down).
  var onDismissed: (() -> Void)?
  /// The share sheet has been presented (milliseconds from the tap).
  var onSharePresented: ((Double) -> Void)?
  private let picture: UIImage
  private let job: ScreenshotJob
  private var sheet: UIActivityViewController?
  private var shareItem: UIBarButtonItem?

  init(image: UIImage, job: ScreenshotJob) {
    picture = image
    self.job = job
    super.init(nibName: nil, bundle: nil)
    title = "Screenshot"
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  /// The sheet in its navigation controller, ready to present: a form sheet (the system adapts it on a compact screen).
  func inNavigationController() -> UINavigationController {
    let nav = UINavigationController(rootViewController: self)
    nav.modalPresentationStyle = .formSheet
    nav.presentationController?.delegate = self
    // An opaque dark grey bar with a white title over the light body, as in Goodnotes (newer systems draw a clear bar over the body, on which
    // a white title cannot be read), and the system's blue on the bar buttons.
    let bar = UINavigationBarAppearance()
    bar.configureWithOpaqueBackground()
    bar.backgroundColor = UIColor(white: 0.33, alpha: 1)
    bar.titleTextAttributes = [.foregroundColor: UIColor.white]
    nav.navigationBar.standardAppearance = bar
    nav.navigationBar.scrollEdgeAppearance = bar
    nav.navigationBar.compactAppearance = bar
    nav.navigationBar.tintColor = .systemBlue
    return nav
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = UIColor(white: 0.937, alpha: 1)
    view.accessibilityIdentifier = "ink-screenshot-preview"
    let cancel = UIBarButtonItem(title: "Cancel", style: .plain, target: self, action: #selector(cancelTapped))
    cancel.accessibilityIdentifier = "ink-screenshot-cancel"
    navigationItem.leftBarButtonItem = cancel
    let share = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), style: .plain, target: self, action: #selector(shareTapped))
    share.accessibilityIdentifier = "ink-screenshot-share"
    share.accessibilityLabel = "Share"
    navigationItem.rightBarButtonItem = share
    shareItem = share

    let imageView = UIImageView(image: picture)
    imageView.translatesAutoresizingMaskIntoConstraints = false
    imageView.contentMode = .scaleAspectFit
    imageView.accessibilityIdentifier = "ink-screenshot-image"
    view.addSubview(imageView)
    let guide = view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      imageView.topAnchor.constraint(equalTo: guide.topAnchor, constant: 20),
      imageView.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -20),
      imageView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
      imageView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
    ])
    // The share sheet is made while this one slides in (creating it is cheap; presenting is the cost), so the tap only presents it.
    sheet = UIActivityViewController(activityItems: [ScreenshotShareItem(job: job, placeholder: picture)], applicationActivities: nil)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isBeingDismissed || navigationController?.isBeingDismissed == true { onDismissed?() }
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { onDismissed?() }

  @objc private func cancelTapped() { dismiss(animated: true) }

  @objc private func shareTapped() {
    guard presentedViewController == nil else { return }
    let tap = CACurrentMediaTime()
    let sheet = self.sheet ?? UIActivityViewController(activityItems: [ScreenshotShareItem(job: job, placeholder: picture)], applicationActivities: nil)
    self.sheet = nil
    sheet.popoverPresentationController?.barButtonItem = shareItem
    sheet.completionWithItemsHandler = { [weak self] _, completed, _, _ in
      guard let self else { return }
      if completed { self.dismiss(animated: true) } else { self.makeSheet() }
    }
    present(sheet, animated: false) { [weak self] in self?.onSharePresented?((CACurrentMediaTime() - tap) * 1000) }
  }

  private func makeSheet() {
    sheet = UIActivityViewController(activityItems: [ScreenshotShareItem(job: job, placeholder: picture)], applicationActivities: nil)
  }
}
#endif
