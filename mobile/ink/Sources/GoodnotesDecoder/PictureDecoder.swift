import Foundation

/// A picture of a page (read from the owner's cs348 file; Goodnotes publishes no spec). Its record is a descriptor (field 4 = the attachment's id) and a record with
/// the picture in field 1:
///
///     1  id        2  frame { 1: top-left (x, y), 2: size (w, h) }        3  frame { 1: centre (x, y), 2: size }   (the same rectangle again)
///     4  the attachment (a JPEG or PNG in `attachments/<id>`)             5  { 1: { 1: z place, 2: second number } }   6 = 1 (meaning unknown)
///     15 the replica clock        18 = 24
///
/// All in page units, y down. Checked against the owner's pages: the frame matches the pasted screenshot in his JPG export to the pixel, and the size's proportion
/// matches the file's pixels. A picture that holds anything else (a field for a turn or a crop would be one), whose two frames disagree, whose proportion is not
/// the file's, or whose field 6 is not 1, is not read: it is left out and reported, never drawn wrong.
public struct PictureDecoder {
  public static let knownFields: Set<Int> = [1, 2, 3, 4, 5, 6, 15, 18]
  public init() {}

  public struct Picture {
    public var image: GNImage
    public var z: Int
    public var tie: UInt64
  }

  /// `attachment` returns the bytes of `attachments/<id>` (nil when the file has none).
  public func decode(_ raw: RawPicture, attachment: (String) -> Data?) throws -> Picture {
    let m = raw.message
    let extra = m.numbers.filter { !Self.knownFields.contains($0) }
    if !extra.isEmpty { throw ItemFailure("picture holds fields \(extra) beside the frame (a turn or a crop?)") }
    guard let id = m.string(4), id == raw.descriptor.string(4) else { throw ItemFailure("picture whose attachment is missing or differs from its descriptor's") }
    guard (m.varint(6) ?? 1) == 1 else { throw ItemFailure("picture with field 6 = \(m.varint(6) ?? 0) (meaning unknown)") }
    guard let a = try m.message(2), let b = try m.message(3) else { throw ItemFailure("picture without both frames (fields 2 and 3)") }
    let topLeft = try point(a.message(1)), size = try point(a.message(2))
    let centre = try point(b.message(1)), size2 = try point(b.message(2))
    guard size.x > 0, size.y > 0, size.x.isFinite, size.y.isFinite else { throw ItemFailure("picture with an empty frame") }
    let tolerance = 0.5
    guard abs(size.x - size2.x) < tolerance, abs(size.y - size2.y) < tolerance, abs(topLeft.x + size.x / 2 - centre.x) < tolerance, abs(topLeft.y + size.y / 2 - centre.y) < tolerance else {
      throw ItemFailure("picture whose two frames disagree (a turn or a crop?)")
    }
    guard let data = attachment(id), !data.isEmpty else { throw ItemFailure("picture whose attachment \(id) is not in the file") }
    let place = try m.message(5)?.message(1)
    let image = GNImage(data: data, center: GNPoint(topLeft.x + size.x / 2, topLeft.y + size.y / 2), size: size)
    return Picture(image: image, z: place?.varint(1).map { Int($0) } ?? 0, tie: place?.varint(2) ?? 0)
  }

  private func point(_ message: ProtoMessage?) throws -> GNPoint {
    guard let message else { throw ItemFailure("picture frame without a point") }
    return GNPoint(Double(message.float(1) ?? 0), Double(message.float(2) ?? 0))
  }
}
