import Foundation
import InkCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends a request, returns the answer. The seam the sync is tested through (a fake server in the tests); `URLSessionTransport` is the real one.
public protocol ApiTransport {
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: ApiTransport {
  private let session: URLSession

  public init(session: URLSession = URLSession(configuration: {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 60
    c.waitsForConnectivity = false
    return c
  }())) {
    self.session = session
  }

  public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw ApiFailure.badResponse("not an HTTP answer") }
    return (data, http)
  }
}

/// What the owner reads when the server does not answer: the server is on the tailnet, so the usual cause is the phone not being on it.
public enum SyncText {
  public static let unreachable = "can't reach server \u{2014} on tailscale?"
}

public enum ApiFailure: Error, Equatable, CustomStringConvertible {
  /// 401: the token is missing or wrong.
  case unauthorized
  /// 404 on a route: the server has no ink notebook support (it was not updated yet).
  case serverLacksInkNotebooks
  case notFound
  case http(Int, String)
  /// No connection, a timeout, a bad address (off the tailnet, the server does not answer).
  case offline(String)
  case badResponse(String)
  case notConfigured

  public var description: String {
    switch self {
    case .unauthorized: return "api token rejected"
    case .serverLacksInkNotebooks: return "this server does not know ink notebooks yet"
    case .notFound: return "not found on the server"
    case .http(let code, let message): return "server error \(code)\(message.isEmpty ? "" : ": " + message)"
    case .offline(let why): return "\(SyncText.unreachable) (\(why))"
    case .badResponse(let why): return "unexpected answer (\(why))"
    case .notConfigured: return "no server address"
    }
  }
}

/// The ink notebooks API (`/api/inknotes`), with the bearer token on every call. The sync engine's only door to the network; nothing else in the app
/// knows a URL.
public final class InkApi {
  private let settings: SyncSettings
  private let transport: ApiTransport

  public init(settings: SyncSettings, transport: ApiTransport = URLSessionTransport()) {
    self.settings = settings
    self.transport = transport
  }

  // MARK: Sync

  public func pull(since revision: Int64) async throws -> WirePullResponse {
    let (data, _) = try await call("GET", "sync/pull", query: [URLQueryItem(name: "since", value: String(revision))])
    return try decode(WirePullResponse.self, data)
  }

  public func push(_ notebooks: [WireNotebook], now: Date) async throws -> [WirePushResult] {
    let body = try WireDates.encoder().encode(WirePushRequest(clientTime: now, notebooks: notebooks))
    let (data, _) = try await call("POST", "sync/push", body: body, contentType: "application/json")
    return try decode(WirePushResponse.self, data).results
  }

  // MARK: Blobs

  /// Every file is named by its content (the SHA-256 of its bytes, which the server checks): an upload never takes the place of another
  /// version's file, so a device whose push then loses (or never comes) cannot damage what the server's row lists.
  public enum BlobKind: Equatable {
    case manifest(hash: String)
    case page(String, hash: String)
    case asset(String)
    /// The notebook's cover (a PNG, page 1 as this device drew it): it has no name, a later one replaces the earlier.
    case cover

    var path: String {
      switch self {
      case .manifest(let hash): return "blobs/manifest/\(hash.lowercased())"
      case .page(let id, let hash): return "blobs/page/\(id.lowercased())/\(hash.lowercased())"
      case .asset(let hash): return "blobs/asset/\(hash.lowercased())"
      case .cover: return "blobs/cover"
      }
    }
  }

  public func put(_ blob: BlobKind, of notebook: String, data: Data) async throws {
    _ = try await call("PUT", "\(notebook.lowercased())/" + blob.path, body: data, contentType: "application/octet-stream", timeout: 300)
  }

  public func get(_ blob: BlobKind, of notebook: String) async throws -> Data {
    try await call("GET", "\(notebook.lowercased())/" + blob.path, timeout: 300).0
  }

  // MARK: The one request

  private func call(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil, contentType: String? = nil, timeout: TimeInterval = 60) async throws -> (Data, HTTPURLResponse) {
    guard let base = settings.effectiveBaseURL else { throw ApiFailure.notConfigured }
    var parts = URLComponents(url: base.appendingPathComponent("api/inknotes/" + path), resolvingAgainstBaseURL: false)
    if !query.isEmpty { parts?.queryItems = query }
    guard let url = parts?.url else { throw ApiFailure.notConfigured }
    var request = URLRequest(url: url, timeoutInterval: timeout)
    request.httpMethod = method
    request.httpBody = body
    if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let token = settings.token.trimmingCharacters(in: .whitespacesAndNewlines)
    if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    let data: Data, response: HTTPURLResponse
    do {
      (data, response) = try await transport.send(request)
    } catch let failure as ApiFailure {
      throw failure
    } catch {
      throw ApiFailure.offline((error as NSError).localizedDescription)
    }
    switch response.statusCode {
    case 200..<300: return (data, response)
    case 401: throw ApiFailure.unauthorized
    case 404:
      // A blob that is not there is a 404 with the server's error body; a route that does not exist is a 404 without one.
      if (try? JSONDecoder().decode(WireError.self, from: data))?.code == "NOT_FOUND" { throw ApiFailure.notFound }
      throw ApiFailure.serverLacksInkNotebooks
    default:
      throw ApiFailure.http(response.statusCode, (try? JSONDecoder().decode(WireError.self, from: data))?.message ?? "")
    }
  }

  private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
    do { return try WireDates.decoder().decode(WireEnvelope<T>.self, from: data).data } catch { throw ApiFailure.badResponse("\(error)") }
  }
}
