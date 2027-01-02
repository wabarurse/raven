import Foundation
import InkCore

/// One page picture by its name on the server: the notebook, the page (lower case UUID) and the SHA-256 of the page FILE it is drawn from.
public struct PictureKey: Hashable, CustomStringConvertible {
  public let notebook: UUID
  public let page: String
  public let hash: String

  public init(notebook: UUID, page: String, hash: String) {
    self.notebook = notebook
    self.page = page.lowercased()
    self.hash = hash.lowercased()
  }

  public var description: String { "\(notebook.uuidString.lowercased())/\(page)/\(hash.prefix(8))" }
}

/// What a page picture is sent through: the server's list of what it holds and the upload. `InkApi` is the real one; the tests' fake is another.
/// A route the server does not have throws `ApiFailure.serverLacksInkNotebooks`, a notebook it does not hold (live) `ApiFailure.notFound`.
public protocol PictureServer {
  func pictures(of notebook: UUID) async throws -> [WirePreview]
  func upload(_ png: Data, as key: PictureKey) async throws
}

extension InkApi: PictureServer {
  public func pictures(of notebook: UUID) async throws -> [WirePreview] { try await previews(of: notebook.uuidString) }

  public func upload(_ png: Data, as key: PictureKey) async throws {
    do {
      try await put(.preview(key.page, hash: key.hash), of: key.notebook.uuidString, data: png)
    } catch ApiFailure.http(400, let message) where message.contains("kind must be") {
      // A server from before the page pictures: its blob route does not know the kind.
      throw ApiFailure.serverLacksInkNotebooks
    }
  }
}

/// Draws one page of a notebook's package as the picture to send (off the main thread; `nil`: it cannot be drawn). The app's is `PagePictureRenderer`.
public protocol PageRendering {
  func renderPicture(notebook package: URL, page: PageID) async -> Data?
}

/// When the pictures may be worked on. The app answers from what the owner is doing and the device's state; tests answer by hand.
public protocol PictureConditions: AnyObject {
  func allows(_ priority: PicturePriority) -> Bool
}

/// What a notebook's pictures are worked on for. The order of the cases is the order of the queue.
public enum PicturePriority: Int, Comparable, CaseIterable {
  /// The slow fill-up of the library: only on Wi-Fi, gently.
  case backfill = 0
  /// A notebook that was just pushed: its changed pages.
  case afterPush = 1
  /// Somebody is waiting for it now (the ask).
  case requested = 2

  public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// The little the pictures remember between launches (no list of what was sent: the server is asked).
public struct PicturePass: Codable, Equatable {
  public var startedAt: Date
  /// The pass walks the library newest first: every notebook edited after this has been looked at. nil: none yet.
  public var verifiedAbove: Date?
  public var completedAt: Date?

  public init(startedAt: Date, verifiedAbove: Date? = nil, completedAt: Date? = nil) {
    self.startedAt = startedAt
    self.verifiedAbove = verifiedAbove
    self.completedAt = completedAt
  }
}

public protocol PictureStateStore: AnyObject {
  /// A server without the picture routes was found: nothing is tried before this.
  var unsupportedUntil: Date? { get set }
  var pass: PicturePass? { get set }
}

public final class DefaultsPictureState: PictureStateStore {
  private let defaults: UserDefaults
  private let passKey = "ravenink.pictures.pass"
  private let unsupportedKey = "ravenink.pictures.unsupportedUntil"

  public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  public var unsupportedUntil: Date? {
    get { defaults.object(forKey: unsupportedKey) as? Date }
    set { if let newValue { defaults.set(newValue, forKey: unsupportedKey) } else { defaults.removeObject(forKey: unsupportedKey) } }
  }

  public var pass: PicturePass? {
    get { defaults.data(forKey: passKey).flatMap { try? JSONDecoder().decode(PicturePass.self, from: $0) } }
    set { if let newValue, let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: passKey) } else { defaults.removeObject(forKey: passKey) } }
  }
}

public final class MemoryPictureState: PictureStateStore {
  public var unsupportedUntil: Date?
  public var pass: PicturePass?
  public init() {}
}
