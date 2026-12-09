import UIKit
import VisionKit

struct ScanError: Error, LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

/// Where scanned pages come from (strategy, injectable, like
/// `PhotoLibrarySource`): Apple's document scanner on a device with a camera,
/// generated pages under UI tests (`-RAVENH_FAKE_SCANS`).
@MainActor
protocol ScanSource: AnyObject {
  /// False without a camera (the simulator): the scan buttons then say so.
  var isSupported: Bool { get }
  /// Opens the scanner and returns the pages the user kept, in order. Empty
  /// when the user cancelled. Throws when the scanner could not run.
  func scan() async throws -> [UIImage]
}

/// VisionKit's `VNDocumentCameraViewController`: edge detection, straightening
/// and several pages per session. Presented full screen over whatever is on top.
@MainActor
final class DocumentCameraSource: NSObject, ScanSource, VNDocumentCameraViewControllerDelegate {
  private var continuation: CheckedContinuation<[UIImage], Error>?

  var isSupported: Bool { VNDocumentCameraViewController.isSupported }

  func scan() async throws -> [UIImage] {
    guard isSupported else { throw ScanError(message: "this device can't scan documents: it has no camera.") }
    guard continuation == nil else { throw ScanError(message: "the scanner is already open.") }
    guard let top = Self.topViewController() else { throw ScanError(message: "could not open the scanner.") }
    let controller = VNDocumentCameraViewController()
    controller.delegate = self
    controller.modalPresentationStyle = .fullScreen
    return try await withCheckedThrowingContinuation { continuation in
      self.continuation = continuation
      top.present(controller, animated: true)
    }
  }

  nonisolated func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
    // Each page leaves VisionKit at camera resolution (≈ 48 MB decoded); shrink
    // it to the stored size before taking the next, so a long session does not
    // hold every full-size page at once.
    let pages = (0..<scan.pageCount).map { index in
      autoreleasepool { Self.downscaled(scan.imageOfPage(at: index)) }
    }
    Task { @MainActor in self.finish(controller, .success(pages)) }
  }

  nonisolated func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
    Task { @MainActor in self.finish(controller, .success([])) }
  }

  nonisolated func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
    Task { @MainActor in self.finish(controller, .failure(error)) }
  }

  private func finish(_ controller: VNDocumentCameraViewController, _ result: Result<[UIImage], Error>) {
    controller.dismiss(animated: true)
    let pending = continuation
    continuation = nil
    pending?.resume(with: result)
  }

  /// The page with its longest side capped at `ScanStore.maxSide` (unchanged when smaller).
  private nonisolated static func downscaled(_ image: UIImage) -> UIImage {
    let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    let ratio = ScanStore.maxSide / max(pixels.width, pixels.height, 1)
    guard ratio < 1 else { return image }
    let target = CGSize(width: (pixels.width * ratio).rounded(), height: (pixels.height * ratio).rounded())
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    return UIGraphicsImageRenderer(size: target, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
  }

  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard var top = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController else { return nil }
    while let presented = top.presentedViewController { top = presented }
    return top
  }
}

/// UI-test stand-in (`-RAVENH_FAKE_SCANS 1|unsupported`): every scan returns
/// two generated paper pages, numbered by session and page; `unsupported`
/// behaves like the simulator without a camera. Nothing opens, nothing leaves the app.
@MainActor
final class GeneratedScanSource: ScanSource {
  let isSupported: Bool
  let pagesPerScan: Int
  private(set) var sessions = 0

  init(supported: Bool = true, pagesPerScan: Int = 2) {
    isSupported = supported
    self.pagesPerScan = pagesPerScan
  }

  func scan() async throws -> [UIImage] {
    guard isSupported else { throw ScanError(message: "this device can't scan documents: it has no camera.") }
    sessions += 1
    let session = sessions
    return (1...max(1, pagesPerScan)).map { Self.page(session: session, number: $0) }
  }

  /// A portrait sheet of paper with ruled lines and "scan <session>.<page>".
  static func page(session: Int, number: Int, size: CGSize = CGSize(width: 850, height: 1100)) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let tints: [UIColor] = [.systemTeal, .systemOrange, .systemPink, .systemGreen, .systemIndigo]
    let tint = tints[(session + number) % tints.count]
    return UIGraphicsImageRenderer(size: size, format: format).image { context in
      UIColor(white: 0.97, alpha: 1).setFill()
      context.fill(CGRect(origin: .zero, size: size))
      tint.setFill()
      context.fill(CGRect(x: 0, y: 0, width: size.width, height: 120))
      UIColor(white: 0.8, alpha: 1).setFill()
      var y: CGFloat = 220
      while y < size.height - 60 {
        context.fill(CGRect(x: 60, y: y, width: size.width - 120, height: 2))
        y += 60
      }
      let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 56), .foregroundColor: UIColor.white]
      ("scan \(session).\(number)" as NSString).draw(at: CGPoint(x: 60, y: 30), withAttributes: attributes)
    }
  }
}

enum ScanSources {
  /// The app's scanner: VisionKit, or the generated stand-in under UI tests.
  @MainActor
  static func makeDefault() -> ScanSource {
    if AppConfig.isUITest, let fake = UserDefaults.standard.string(forKey: "RAVENH_FAKE_SCANS") {
      return GeneratedScanSource(supported: fake != "unsupported")
    }
    return DocumentCameraSource()
  }
}
