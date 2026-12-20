import Foundation
import InkCore

/// Where the natural width of a notebook came from.
public enum NaturalWidthSource: String, Codable, Equatable { case preview, device, fallback }

/// ravenh's drawings are in natural points of the iPad they were written on (the iPad's shorter screen side minus 32), and the file does not say which iPad.
/// The width is guessed per notebook: the first page's preview PNG (exported at scale 2 of the page, so its pixel width / 2) when it is a Letter-shaped paged
/// page; else the importing device's own (only when it is an iPad); else a constant. Pure.
public enum NaturalWidthEstimator {
  public static func estimate(previewPixels: (width: Int, height: Int)?, deviceShortSide: Double?, isInfinite: Bool) -> (width: Double, source: NaturalWidthSource) {
    if !isInfinite, let p = previewPixels, p.width > 0 {
      let width = Double(p.width) / ImportCalibration.previewScale
      let aspect = Double(p.height) / Double(p.width)
      if ImportCalibration.plausibleNaturalWidth.contains(width), abs(aspect - 11.0 / 8.5) < 0.04 { return (width, .preview) }
    }
    if let side = deviceShortSide {
      let width = side - 32
      if ImportCalibration.plausibleDeviceWidth.contains(width) { return (width, .device) }
    }
    return (ImportCalibration.defaultNaturalWidth, .fallback)
  }
}

/// The size of a PNG or JPEG from its header (no decode).
public enum ImageHeader {
  public static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
    let b = [UInt8](data.prefix(32))
    if b.count >= 24, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 {
      func be(_ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
      let w = be(16), h = be(20)
      return w > 0 && h > 0 ? (w, h) : nil
    }
    return nil
  }
}
