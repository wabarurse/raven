import Foundation
import CoreGraphics
import InkCore

/// PDFs made in code (no binary file anywhere): the tests' and the UI tests' import fixtures. A small PDF writer: a catalog, a page tree, one
/// Helvetica font, and a page and a content stream per page, with a correct cross-reference table, so CoreGraphics reads it as any PDF.
///
/// A page is drawn in the PDF's own (unrotated, y up) space: coloured rectangles and an optional text label. Every page of `sample` has the same
/// layout (so a test knows what colour is where without a reader of its own): the left half of the page red, the right half blue, and a green
/// square of 40 x 40 points at the page's top-left corner, as the PDF is before the page's rotation is applied.
public enum GeneratedPDF {
  public struct Fill: Equatable {
    public var x, y, width, height: Double
    public var red, green, blue: Double

    public init(x: Double, y: Double, width: Double, height: Double, red: Double, green: Double, blue: Double) {
      self.x = x; self.y = y; self.width = width; self.height = height
      self.red = red; self.green = green; self.blue = blue
    }
  }

  public struct PageSpec: Equatable {
    /// The media box, in points.
    public var width: Double
    public var height: Double
    /// The crop box as (left, bottom, right, top) in PDF space, if the page has one.
    public var cropBox: [Double]?
    /// /Rotate: 0, 90, 180 or 270 (clockwise, as a viewer shows the page).
    public var rotate: Int
    public var fills: [Fill]
    public var label: String?

    public init(width: Double, height: Double, cropBox: [Double]? = nil, rotate: Int = 0, fills: [Fill] = [], label: String? = nil) {
      self.width = width
      self.height = height
      self.cropBox = cropBox
      self.rotate = rotate
      self.fills = fills
      self.label = label
    }

    /// Red left half, blue right half, a green square at the top-left of the media box.
    public static func standard(width: Double, height: Double, cropBox: [Double]? = nil, rotate: Int = 0, label: String? = nil) -> PageSpec {
      let box = cropBox ?? [0, 0, width, height]
      let w = box[2] - box[0], h = box[3] - box[1]
      return PageSpec(
        width: width, height: height, cropBox: cropBox, rotate: rotate,
        fills: [
          Fill(x: box[0], y: box[1], width: w / 2, height: h, red: 0.9, green: 0.1, blue: 0.1),
          Fill(x: box[0] + w / 2, y: box[1], width: w / 2, height: h, red: 0.1, green: 0.1, blue: 0.9),
          Fill(x: box[0], y: box[3] - 40, width: 40, height: 40, red: 0.1, green: 0.8, blue: 0.1),
        ], label: label)
    }
  }

  public static let green = (r: UInt8(26), g: UInt8(204), b: UInt8(26))
  public static let red = (r: UInt8(230), g: UInt8(26), b: UInt8(26))
  public static let blue = (r: UInt8(26), g: UInt8(26), b: UInt8(230))

  /// A PDF of these pages.
  public static func make(_ pages: [PageSpec]) -> Data {
    var objects: [String] = []   // objects[i] is the body of object i + 1
    let pageObject = { (index: Int) in 4 + 2 * index }
    objects.append("<< /Type /Catalog /Pages 2 0 R >>")
    objects.append("<< /Type /Pages /Count \(pages.count) /Kids [\(pages.indices.map { "\(pageObject($0)) 0 R" }.joined(separator: " "))] >>")
    objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    for (index, page) in pages.enumerated() {
      func n(_ v: Double) -> String { String(format: "%.3f", v) }
      var dictionary = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(n(page.width)) \(n(page.height))]"
      if let crop = page.cropBox, crop.count == 4 { dictionary += " /CropBox [\(crop.map(n).joined(separator: " "))]" }
      if page.rotate != 0 { dictionary += " /Rotate \(page.rotate)" }
      dictionary += " /Resources << /Font << /F1 3 0 R >> >> /Contents \(pageObject(index) + 1) 0 R >>"
      objects.append(dictionary)
      var content = ""
      for fill in page.fills {
        content += "\(n(fill.red)) \(n(fill.green)) \(n(fill.blue)) rg \(n(fill.x)) \(n(fill.y)) \(n(fill.width)) \(n(fill.height)) re f\n"
      }
      if let label = page.label {
        let escaped = label.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)")
        content += "1 1 1 rg BT /F1 28 Tf 60 60 Td (\(escaped)) Tj ET\n"
      }
      objects.append("<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream")
    }

    var out = Data("%PDF-1.4\n".utf8)
    var offsets: [Int] = []
    for (i, body) in objects.enumerated() {
      offsets.append(out.count)
      out.append(Data("\(i + 1) 0 obj\n\(body)\nendobj\n".utf8))
    }
    let xref = out.count
    var table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
    for offset in offsets { table += String(format: "%010d 00000 n \n", offset) }
    table += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
    out.append(Data(table.utf8))
    return out
  }

  /// The pages of the tests' and the UI tests' sample PDF, in order, repeating after four: Letter, A4 landscape, Letter turned a quarter (it
  /// shows landscape: 792 x 612), and a page whose crop box cuts a margin off a larger media box (600 x 800).
  public static func samplePages(count: Int) -> [PageSpec] {
    let kinds: [(Int) -> PageSpec] = [
      { PageSpec.standard(width: 612, height: 792, label: "page \($0 + 1)") },
      { PageSpec.standard(width: 842, height: 595, label: "page \($0 + 1)") },
      { PageSpec.standard(width: 612, height: 792, rotate: 90, label: "page \($0 + 1)") },
      { PageSpec.standard(width: 700, height: 900, cropBox: [50, 50, 650, 850], label: "page \($0 + 1)") },
    ]
    return (0..<max(count, 1)).map { kinds[$0 % kinds.count]($0) }
  }

  public static func sample(pageCount: Int) -> Data { make(samplePages(count: pageCount)) }

  /// A PDF that needs a password to open (RC4 128-bit, a user password): import must refuse it.
  public static func encrypted(password: String = "secret") -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let info: [CFString: Any] = [kCGPDFContextUserPassword: password, kCGPDFContextOwnerPassword: password + "-owner", kCGPDFContextEncryptionKeyLength: 128]
    guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary) else { return Data() }
    context.beginPDFPage(nil)
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 100, y: 100, width: 200, height: 200))
    context.endPDFPage()
    context.closePDF()
    return data as Data
  }
}
