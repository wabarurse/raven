import Foundation
import InkCore

/// Which pictures a notebook lacks on the server. The server's own list is the only record of what was sent: a picture it dropped (its clean-up, a
/// page whose ink went back to an earlier version) is simply missing again.
///
/// What is wanted: a picture for each page file this device holds that the server's row for the notebook lists with the very hash the file has here
/// (`SyncMark.uploaded` is what the server lists: set by a push that was applied and by a download). Pages without a file (no ink, no picture on them: the
/// notebook file format keeps none) have no name on the server and no picture. A page whose file has changed here since the push is not wanted: it gets its
/// picture after its own push.
enum PicturePlanner {
  struct Wanted: Equatable {
    let key: PictureKey
    let file: URL
  }

  /// `nil` for a notebook that is not on the server yet (never pushed, deleted).
  static func missing(record: NotebookRecord, package: URL, onServer: [WirePreview]) -> [Wanted]? {
    guard !record.isDeleted, record.sync.serverRevision > 0 else { return nil }
    let have = Set(onServer.map { "\($0.pageId.lowercased())/\($0.hash.lowercased())" })
    var out: [Wanted] = []
    for file in PackageFiles.scan(package) {
      guard case .page(let id) = file.kind, let hash = record.sync.uploaded[file.name], !hash.isEmpty else { continue }
      if have.contains("\(id)/\(hash.lowercased())") { continue }
      out.append(Wanted(key: PictureKey(notebook: record.id, page: id, hash: hash), file: file.url))
    }
    return out
  }

  /// Whether the library's notebook can have pictures at all (one the server lists with pages): the fill-up's candidates.
  static func isCandidate(_ record: NotebookRecord) -> Bool {
    !record.isDeleted && record.sync.serverRevision > 0 && record.sync.uploaded.keys.contains { $0.hasPrefix("pages/") }
  }
}
