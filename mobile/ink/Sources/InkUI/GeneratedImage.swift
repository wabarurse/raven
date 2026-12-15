#if canImport(UIKit)
import UIKit
import CoreGraphics
import ImageIO

/// A picture made by the app for tests (the photo picker cannot be driven): four flat quadrants whose colours are rotated by `seed`, so
/// that every generated picture is a different file (the notebook stores a picture once however often it is inserted), a white
/// frame one tenth of the short side wide and a black dot at the top-left quadrant's middle so a turned or flipped placement shows.
enum GeneratedImage {
  static let palette: [(UInt8, UInt8, UInt8)] = [(230, 40, 40), (40, 200, 70), (50, 90, 235), (240, 210, 40)]

  /// PNG bytes of a `width` x `height` picture.
  static func png(width: Int, height: Int, seed: Int) -> Data? {
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
    func fill(_ colour: (UInt8, UInt8, UInt8), _ rect: CGRect) {
      context.setFillColor(red: CGFloat(colour.0) / 255, green: CGFloat(colour.1) / 255, blue: CGFloat(colour.2) / 255, alpha: 1)
      context.fill(rect)
    }
    let w = CGFloat(width), h = CGFloat(height)
    // CGContext's origin is the bottom-left: the top-left quadrant is the one at y = h/2.
    fill(palette[seed % 4], CGRect(x: 0, y: h / 2, width: w / 2, height: h / 2))
    fill(palette[(seed + 1) % 4], CGRect(x: w / 2, y: h / 2, width: w / 2, height: h / 2))
    fill(palette[(seed + 2) % 4], CGRect(x: 0, y: 0, width: w / 2, height: h / 2))
    fill(palette[(seed + 3) % 4], CGRect(x: w / 2, y: 0, width: w / 2, height: h / 2))
    let frame = min(w, h) / 10
    context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 1)
    context.setLineWidth(frame)
    context.stroke(CGRect(x: frame / 2, y: frame / 2, width: w - frame, height: h - frame))
    context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    context.fillEllipse(in: CGRect(x: w / 4 - frame / 2, y: h * 3 / 4 - frame / 2, width: frame, height: frame))
    // The seed itself, in the bottom row of the frame (a pixel per bit, barely off white): the colours repeat every four seeds, the files
    // must not (the notebook keeps one file per distinct picture).
    context.setFillColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1)
    for bit in 0..<16 where seed >> bit & 1 == 1 { context.fill(CGRect(x: CGFloat(bit), y: 0, width: 1, height: 1)) }
    guard let cg = context.makeImage() else { return nil }
    let out = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, cg, nil)
    return CGImageDestinationFinalize(destination) ? out as Data : nil
  }
}
#endif
