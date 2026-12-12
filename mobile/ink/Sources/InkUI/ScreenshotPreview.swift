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
/// the item, the written file (the system asks on a secondary thread, so waiting for the job there costs the main thread nothing).
final class ScreenshotShareItem: UIActivityItemProvider, @unchecked Sendable {
  private let job: ScreenshotJob

  init(job: ScreenshotJob, placeholder: UIImage) {
    self.job = job
    super.init(placeholderItem: placeholder)
  }

  override var item: Any { job.waitForFile() ?? placeholderItem as Any }
}

/// The screenshot's preview, as in ravenh: a dimmed layer over the whole window and a rounded card with the picture (aspect fit, on white)
/// and Cancel, Copy and Share as native buttons. It shows the picture as it is rendered; nothing waits for an encoder. Cancel only takes
/// the card down (the lasso selection is untouched); Copy and Share are the owner's to perform with the job's PNG.
final class ScreenshotPreview: UIView {
  var onCancel: (() -> Void)?
  var onCopy: (() -> Void)?
  var onShare: ((UIView) -> Void)?
  private let card = UIView()
  private let shareButton: UIButton

  /// `image`: the picture; the card is `328` points wide (as ravenh's), as tall as the picture's shape asks, within 60...380.
  init(image: UIImage, frame: CGRect) {
    var shareConfig = UIButton.Configuration.filled()
    shareConfig.title = "Share"
    shareButton = UIButton(configuration: shareConfig)
    super.init(frame: frame)
    autoresizingMask = [.flexibleWidth, .flexibleHeight]
    backgroundColor = UIColor.black.withAlphaComponent(0.55)
    accessibilityIdentifier = "ink-screenshot-preview"

    card.translatesAutoresizingMaskIntoConstraints = false
    card.backgroundColor = .secondarySystemBackground
    card.layer.cornerRadius = 16
    card.layer.masksToBounds = true
    addSubview(card)

    let imageView = UIImageView(image: image)
    imageView.translatesAutoresizingMaskIntoConstraints = false
    imageView.contentMode = .scaleAspectFit
    imageView.backgroundColor = .white
    imageView.layer.cornerRadius = 8
    imageView.layer.masksToBounds = true
    imageView.accessibilityIdentifier = "ink-screenshot-image"
    card.addSubview(imageView)

    let cancelButton = UIButton(type: .system, primaryAction: UIAction(title: "Cancel") { [weak self] _ in self?.onCancel?() })
    cancelButton.accessibilityIdentifier = "ink-screenshot-cancel"
    cancelButton.translatesAutoresizingMaskIntoConstraints = false

    var copyConfig = UIButton.Configuration.tinted()
    copyConfig.title = "Copy"
    let copyButton = UIButton(configuration: copyConfig, primaryAction: UIAction { [weak self] _ in self?.onCopy?() })
    copyButton.accessibilityIdentifier = "ink-screenshot-copy"
    copyButton.translatesAutoresizingMaskIntoConstraints = false

    shareButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.onShare?(self.shareButton)
    }, for: .primaryActionTriggered)
    shareButton.accessibilityIdentifier = "ink-screenshot-share"
    shareButton.translatesAutoresizingMaskIntoConstraints = false

    card.addSubview(cancelButton)
    card.addSubview(copyButton)
    card.addSubview(shareButton)

    let displayWidth: CGFloat = 328
    let ratio = image.size.height / max(image.size.width, 1)
    let displayHeight = min(max(displayWidth * ratio, 60), 380)
    NSLayoutConstraint.activate([
      card.centerXAnchor.constraint(equalTo: centerXAnchor),
      card.centerYAnchor.constraint(equalTo: centerYAnchor),
      card.widthAnchor.constraint(equalToConstant: displayWidth + 32),

      imageView.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
      imageView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
      imageView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
      imageView.heightAnchor.constraint(equalToConstant: displayHeight),

      cancelButton.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
      cancelButton.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 16),
      cancelButton.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
      cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

      copyButton.leadingAnchor.constraint(greaterThanOrEqualTo: cancelButton.trailingAnchor, constant: 12),
      copyButton.trailingAnchor.constraint(equalTo: shareButton.leadingAnchor, constant: -12),
      copyButton.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),
      copyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      shareButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
      shareButton.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),
      shareButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
#endif
