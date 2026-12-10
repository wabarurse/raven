#if canImport(UIKit)
import UIKit
import InkCore

/// The system pasteboard as the engine's clipboard: the engine's archive under its own type, and a PNG next to it for other apps.
///
/// Asking whether ink is there (`hasInk`) uses `contains(pasteboardTypes:)`, which never reads the content and so never makes iOS
/// ask the user whether this app may paste from another one; the archive is read only when the user pastes.
final class SystemClipboard: ClipboardStore {
  private let board: UIPasteboard
  static let imageType = "public.png"

  init(board: UIPasteboard = .general) { self.board = board }

  var hasInk: Bool { board.contains(pasteboardTypes: [ClipboardArchive.typeIdentifier]) }
  var changeCount: Int { board.changeCount }

  /// `hasImages` does not count a picture that is only HEIC (what a camera photo is), so those types are asked for by name. Neither question
  /// shows the paste prompt; reading does.
  var hasImage: Bool { board.hasImages || board.contains(pasteboardTypes: ["public.heic", "public.heif"]) }

  /// The picture as the app that copied it wrote it (a photo from Photos is HEIC or JPEG), PNG and TIFF last.
  func readImageData() -> Data? {
    for type in ["public.heic", "public.jpeg", "public.png", "public.tiff"] { if let data = board.data(forPasteboardType: type) { return data } }
    return board.image?.pngData()
  }

  func readArchive() -> Data? { board.data(forPasteboardType: ClipboardArchive.typeIdentifier) }

  @discardableResult
  func write(archive: Data, image: Data?) -> Int {
    var item: [String: Any] = [ClipboardArchive.typeIdentifier: archive]
    if let image { item[Self.imageType] = image }
    board.setItems([item], options: [:])
    return board.changeCount
  }

  func attachImage(_ png: Data, ifUnchangedSince changeCount: Int) {
    guard board.changeCount == changeCount, let archive = readArchive() else { return }
    board.setItems([[ClipboardArchive.typeIdentifier: archive, Self.imageType: png]], options: [:])
  }
}
#endif
