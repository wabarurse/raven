import Foundation
import InkCore

/// Makes one notebook's missing pictures, one page at a time: asks the server what it holds, draws what is missing, sends it.
///
/// The hash rule: a picture is named by the hash of the page file it was drawn from, and it is only sent if it WAS drawn from that file. The file is
/// hashed before the drawing (it must still be the version the server lists: a newer one is not drawn, its own push brings its own picture) and after
/// (a save while it was drawn: the picture is thrown away). Nothing is ever sent under a hash the drawing was not made from.
///
/// One notebook at a time across the app (`AsyncMutex`): at most one picture drawn and one request in flight, whoever asks.
final class PictureWorker {
  enum Outcome: Equatable {
    /// `sent` uploaded; `skipped` no longer wanted (the page changed or went, the notebook moved on); `failed` could not be drawn or were refused (not tried again this session).
    case done(sent: Int, skipped: Int, failed: Int)
    /// The server or the connection did not answer: try later.
    case retryLater(String)
    /// The server has no page pictures (an older one): stop for a day.
    case unsupported
    /// The server holds no live notebook with this id (never pushed, deleted).
    case notOnServer
    /// The owner began writing, or the caller's time was up; what was not done is asked of the server again.
    case interrupted(sent: Int)
  }

  private let library: NotebookLibrary
  private let server: PictureServer
  private let renderer: PageRendering
  private let conditions: PictureConditions
  private let sleeper: (TimeInterval) async -> Void
  private let mutex = AsyncMutex()
  /// Pictures that could not be drawn or that the server refused: not tried again before the next launch.
  private var givenUp = Set<PictureKey>()
  private let lock = NSLock()

  init(library: NotebookLibrary, server: PictureServer, renderer: PageRendering, conditions: PictureConditions, sleeper: @escaping (TimeInterval) async -> Void) {
    self.library = library
    self.server = server
    self.renderer = renderer
    self.conditions = conditions
    self.sleeper = sleeper
  }

  /// `pace`: the wait after each picture sent (the fill-up is slow on purpose).
  func process(_ notebook: UUID, priority: PicturePriority, pace: TimeInterval) async -> Outcome {
    await mutex.withLock { await self.run(notebook, priority: priority, pace: pace) }
  }

  private func run(_ notebook: UUID, priority: PicturePriority, pace: TimeInterval) async -> Outcome {
    guard let record = library.record(notebook), PicturePlanner.isCandidate(record) else { return .notOnServer }
    let listed: [WirePreview]
    do { listed = try await server.pictures(of: notebook) } catch { return Self.classify(error, listing: true) }
    // The record as it is after the answer (a push may have come in).
    guard let current = library.record(notebook), let wanted = PicturePlanner.missing(record: current, package: library.packageURL(notebook), onServer: listed) else { return .notOnServer }
    var sent = 0, skipped = 0, failed = 0
    for item in wanted {
      if Task.isCancelled || !conditions.allows(priority) { return .interrupted(sent: sent) }
      if isGivenUp(item.key) { failed += 1; continue }
      guard let page = UUID(uuidString: item.key.page) else { skipped += 1; continue }
      // Before: still the file the server lists?
      guard Self.hash(of: item.file) == item.key.hash else { skipped += 1; continue }
      guard let png = await renderer.renderPicture(notebook: library.packageURL(notebook), page: PageID(page)), !png.isEmpty else {
        giveUp(item.key); failed += 1; continue
      }
      // After: the very file that was drawn.
      guard Self.hash(of: item.file) == item.key.hash else { skipped += 1; continue }
      // And the notebook is still at that version on the server's side of the books (another push, a delete, moved on).
      guard let now = library.record(notebook), !now.isDeleted, now.sync.uploaded["pages/" + item.key.page] == item.key.hash else { skipped += 1; continue }
      do {
        try await server.upload(png, as: item.key)
        sent += 1
      } catch {
        switch Self.classify(error, listing: false) {
        case .done: giveUp(item.key); failed += 1   // refused (a 4xx): this picture is not going to be taken
        case let other: return other
        }
      }
      if pace > 0 && !Task.isCancelled { await sleeper(pace) }
    }
    return .done(sent: sent, skipped: skipped, failed: failed)
  }

  /// `.done` here means "this one picture is refused, go on".
  static func classify(_ error: Error, listing: Bool) -> Outcome {
    if error is CancellationError { return .interrupted(sent: 0) }
    switch error as? ApiFailure {
    case .serverLacksInkNotebooks?: return .unsupported
    // The list of a server that keeps no pictures is a NOT_FOUND too; an upload's NOT_FOUND is a notebook the server does not hold.
    case .notFound?: return listing ? .unsupported : .notOnServer
    case .http(let code, _)? where (400..<500).contains(code) && code != 408 && code != 429: return listing ? .retryLater("server error \(code)") : .done(sent: 0, skipped: 0, failed: 1)
    case .offline(let why)?: return .retryLater(why)
    case .some(let other): return .retryLater(other.description)
    case nil: return .retryLater("\(error)")
    }
  }

  private func isGivenUp(_ key: PictureKey) -> Bool { lock.lock(); defer { lock.unlock() }; return givenUp.contains(key) }
  private func giveUp(_ key: PictureKey) { lock.lock(); givenUp.insert(key); lock.unlock() }

  static func hash(of file: URL) -> String? { (try? Data(contentsOf: file)).map { Digest.hex($0) } }
}
