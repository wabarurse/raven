#if canImport(UIKit)
import UIKit
import AVFoundation
import VisionKit
import InkCore
import InkRender

/// Apple's document scanner: `VNDocumentCameraViewController` (edge detection, straightening, several pages a session), presented full screen over
/// whatever is on top. Each page leaves VisionKit at camera resolution (about 48 MB decoded): it is encoded to the stored size before the next is
/// taken, so a long session never holds every full-size page at once.
@MainActor
public final class DocumentCameraSource: NSObject, ScanSource, VNDocumentCameraViewControllerDelegate {
  private var continuation: CheckedContinuation<[ScannedPage], Error>?

  public override init() { super.init() }

  public var isSupported: Bool { VNDocumentCameraViewController.isSupported }

  public func scan() async throws -> [ScannedPage] {
    guard isSupported else { throw ScanError.noCamera }
    guard continuation == nil else { throw ScanError.busy }
    // Denied or restricted camera access: VisionKit would show a black screen. Not determined asks the first time (VisionKit does).
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .denied, .restricted: throw ScanError.cameraDenied
    default: break
    }
    guard let top = Self.topViewController() else { throw ScanError("Could not open the scanner.") }
    let controller = VNDocumentCameraViewController()
    controller.delegate = self
    controller.modalPresentationStyle = .fullScreen
    return try await withCheckedThrowingContinuation { continuation in
      self.continuation = continuation
      top.present(controller, animated: true)
    }
  }

  /// VisionKit calls this on the main thread. Each page is a camera-size image (about 3024 x 4032, 48 MB decoded) to decode, scale and encode: done on a
  /// queue of its own, one page at a time, so a 20-page session does not hold the main thread (the app froze under the scanner's "Save" for the whole
  /// batch) and never holds more than one full-size page.
  nonisolated public func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
    let box = ScanBox(scan)
    Self.encodeQueue.async {
      var pages: [ScannedPage] = []
      var failure: Error?
      for index in 0..<box.scan.pageCount {
        autoreleasepool {
          do {
            guard let image = box.scan.imageOfPage(at: index).cgImage else { throw ScanError("A scanned page could not be read.") }
            pages.append(try ScanImageEncoder.encode(image))
          } catch { failure = error }
        }
        if failure != nil { break }
      }
      let result: Result<[ScannedPage], Error> = failure.map { .failure($0) } ?? .success(pages)
      Task { @MainActor in self.finish(controller, result) }
    }
  }

  private static let encodeQueue = DispatchQueue(label: "ink.scan-encode", qos: .userInitiated)

  nonisolated public func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
    Task { @MainActor in self.finish(controller, .success([])) }
  }

  nonisolated public func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
    Task { @MainActor in self.finish(controller, .failure(ScanError(error.localizedDescription))) }
  }

  private func finish(_ controller: VNDocumentCameraViewController, _ result: Result<[ScannedPage], Error>) {
    controller.dismiss(animated: true)
    let pending = continuation
    continuation = nil
    pending?.resume(with: result)
  }

  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard var top = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController else { return nil }
    while let presented = top.presentedViewController { top = presented }
    return top
  }
}

/// VisionKit's scan, handed to the encode queue (it is only read there, page by page, after VisionKit is done with it).
private final class ScanBox: @unchecked Sendable {
  let scan: VNDocumentCameraScan
  init(_ scan: VNDocumentCameraScan) { self.scan = scan }
}

/// The UI tests' stand-in (`-RAVENINK_FAKE_SCANS 1|unsupported|denied`): every scan returns generated paper pages, numbered by session and page;
/// `unsupported` behaves like the simulator without a camera, `denied` like a camera the person refused. Nothing opens, nothing leaves the app.
@MainActor
public final class GeneratedScanSource: ScanSource {
  public let isSupported: Bool
  public let denied: Bool
  public let pagesPerScan: Int
  public private(set) var sessions = 0

  public init(supported: Bool = true, denied: Bool = false, pagesPerScan: Int = 2) {
    isSupported = supported
    self.denied = denied
    self.pagesPerScan = pagesPerScan
  }

  public func scan() async throws -> [ScannedPage] {
    guard isSupported else { throw ScanError.noCamera }
    if denied { throw ScanError.cameraDenied }
    sessions += 1
    let session = sessions
    return try (1...max(1, pagesPerScan)).map { number in
      guard let image = Self.page(session: session, number: number).cgImage else { throw ScanError("Could not make a page.") }
      return try ScanImageEncoder.encode(image)
    }
  }

  /// A portrait sheet of paper: a coloured band, ruled lines and "scan <session>.<page>"; odd pages are landscape to cover both proportions.
  public static func page(session: Int, number: Int) -> UIImage {
    let size = number % 2 == 1 ? CGSize(width: 850, height: 1100) : CGSize(width: 1100, height: 850)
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

public enum ScanSources {
  /// The app's scanner: VisionKit, or the generated stand-in under a UI test that asks for it.
  @MainActor
  public static func makeDefault(options: InkLaunchOptions = .current) -> ScanSource {
    if options.uiTest, let fake = options.fakeScans {
      return GeneratedScanSource(supported: fake != "unsupported", denied: fake == "denied")
    }
    return DocumentCameraSource()
  }
}
#endif
