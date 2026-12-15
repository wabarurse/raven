import Foundation

/// One scanned page as the app keeps and imports it: the JPEG bytes (opaque, the long side capped at `ScanLimits.maxSide`) and the pixel size.
public struct ScannedPage: Equatable {
  public let jpeg: Data
  public let width: Int
  public let height: Int

  public init(jpeg: Data, width: Int, height: Int) {
    self.jpeg = jpeg
    self.width = width
    self.height = height
  }

  /// Width over height (a Letter portrait scan is about 0.77).
  public var aspect: Double { height > 0 ? Double(width) / Double(height) : PageSize.standard.x / PageSize.standard.y }
}

public enum ScanLimits {
  /// The longest side of a stored scan, in pixels (about 200 dpi on Letter; ravenh's cap, so a scan is as sharp as a PDF page imported at 150 dpi).
  public static let maxSide = 2200.0
  public static let jpegQuality = 0.85
}

/// Why a scan could not be made; the message is for the person holding the iPad.
public struct ScanError: Error, Equatable, CustomStringConvertible {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var description: String { message }

  public static let noCamera = ScanError("This device can't scan documents: it has no camera.")
  public static let cameraDenied = ScanError("Camera access is off. Allow it for ravenink in Settings → Privacy & Security → Camera, then scan again.")
  public static let busy = ScanError("The scanner is already open.")
}

/// Where scanned pages come from (a strategy, injected like the photo library): Apple's document scanner on a device with a camera, generated pages
/// under a UI test (`-RAVENINK_FAKE_SCANS`). The pages come back already encoded (`ScannedPage`), so nothing above this line touches an image type.
public protocol ScanSource: AnyObject {
  /// False without a camera (the simulator): the app then offers no scan button.
  var isSupported: Bool { get }
  /// Opens the scanner and returns the pages the user kept, in order; empty when the user cancelled. Throws a `ScanError` when it could not run.
  func scan() async throws -> [ScannedPage]
}
