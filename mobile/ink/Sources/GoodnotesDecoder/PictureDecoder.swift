import Foundation

/// A picture of a page (read from the owner's files; Goodnotes publishes no spec). Its record is a descriptor (field 4 = the attachment's id) and a record with
/// the picture in field 1:
///
///     1  id        2  frame { 1: top-left (x, y), 2: size (w, h) }        3  frame { 1: centre (x, y), 2: size, 3: turn }
///     4  the attachment (a JPEG or PNG in `attachments/<id>`)             5  { 1: { 1: z place, 2: second number } }   6 = 1 (meaning unknown, may be left out)
///     7  an id (on a picture whose file was edited: the file in 4 is the edited one and this names another)
///     15 the replica clock        18 = 24
///
/// All in page units, y down. Frame 3 is where the picture is placed: its centre, its size BEFORE the turn, and the turn in radians (left out when 0). Frame 2 is the
/// bounding rectangle of that placement, so the two agree in every file seen (without a turn they are the same rectangle); when they do not, the picture is left out
/// and reported rather than drawn wrong. A picture whose proportion differs from its file's was stretched on the page (Goodnotes allows it); the converter keeps that.
/// The turn's direction is read as clockwise like ravenink's own; the only turned picture in hand is a solid white patch turned 270 degrees, which looks the same
/// either way, so that is not proven.
public struct PictureDecoder {
  public static let knownFields: Set<Int> = [1, 2, 3, 4, 5, 6, 7, 15, 18]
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
    if !extra.isEmpty { throw ItemFailure("picture holds fields \(extra) beside the frames (a crop?)") }
    if m.has(7), m.bytes(7) == nil { throw ItemFailure("picture whose field 7 is not an id (fields [7] holds a number: a turn or a crop?)") }
    guard let id = m.string(4), id == raw.descriptor.string(4) else { throw ItemFailure("picture whose attachment is missing or differs from its descriptor's") }
    guard (m.varint(6) ?? 1) == 1 else { throw ItemFailure("picture with field 6 = \(m.varint(6) ?? 0) (meaning unknown)") }
    guard let a = try m.message(2), let b = try m.message(3) else { throw ItemFailure("picture without both frames (fields 2 and 3)") }
    guard Set(a.numbers).isSubset(of: [1, 2]), Set(b.numbers).isSubset(of: [1, 2, 3]) else { throw ItemFailure("picture frame with fields \(a.numbers) and \(b.numbers)") }
    let topLeft = try point(a.message(1)), bounds = try point(a.message(2))
    let centre = try point(b.message(1)), size = try point(b.message(2))
    let turn = Double(b.float(3) ?? 0)
    guard size.x > 0, size.y > 0, size.x.isFinite, size.y.isFinite, turn.isFinite else { throw ItemFailure("picture with an empty frame") }
    let boundW = abs(size.x * cos(turn)) + abs(size.y * sin(turn))
    let boundH = abs(size.x * sin(turn)) + abs(size.y * cos(turn))
    let tolerance = 0.5
    guard abs(bounds.x - boundW) < tolerance, abs(bounds.y - boundH) < tolerance, abs(topLeft.x + bounds.x / 2 - centre.x) < tolerance, abs(topLeft.y + bounds.y / 2 - centre.y) < tolerance else {
      throw ItemFailure("picture whose two frames disagree (turn \(turn))")
    }
    // An edited picture's current file (field 4) may not be in the export; its descriptor's field 7 then names the stored file, whose proportion is the frame's.
    let candidates = [id] + [raw.descriptor.string(7)].compactMap { $0 }
    guard let data = candidates.compactMap({ attachment($0) }).first(where: { !$0.isEmpty }) else { throw ItemFailure("picture whose attachment \(id) is not in the file") }
    let place = try m.message(5)?.message(1)
    let image = GNImage(data: data, center: centre, size: size, angle: turn)
    return Picture(image: image, z: place?.varint(1).map { Int($0) } ?? 0, tie: place?.varint(2) ?? 0)
  }

  private func point(_ message: ProtoMessage?) throws -> GNPoint {
    guard let message else { throw ItemFailure("picture frame without a point") }
    return GNPoint(Double(message.float(1) ?? 0), Double(message.float(2) ?? 0))
  }
}
