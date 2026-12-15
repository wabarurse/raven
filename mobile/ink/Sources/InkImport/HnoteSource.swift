import Foundation
import InkLibrary
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One file of an hnote on the server.
public enum HnoteBlob: Equatable {
  case drawing(hnote: String, page: String)
  case preview(hnote: String, page: String)
  case background(hnote: String, page: String)
  case image(hnote: String, page: String, image: String)

  public var path: String {
    switch self {
    case .drawing(let h, let p): return "api/hnotes/\(h)/pages/\(p)/blobs/drawing"
    case .preview(let h, let p): return "api/hnotes/\(h)/pages/\(p)/blobs/preview"
    case .background(let h, let p): return "api/hnotes/\(h)/pages/\(p)/blobs/background"
    case .image(let h, let p, let i): return "api/hnotes/\(h)/pages/\(p)/blobs/images/\(i)"
    }
  }
}

/// Where the importer reads ravenh's notebooks from (strategy). READ ONLY by construction: there is no method that writes.
public protocol HnoteSource {
  /// Every live notebook with its pages (the server's sync snapshot).
  func snapshot() async throws -> [HnoteDTO]
  /// The bytes of one file; nil when the server has none (a 404).
  func data(of blob: HnoteBlob) async throws -> Data?
}

/// The real server, through the app's own transport seam and the sync settings (address, token on every call). Only GET requests are ever made.
public final class ServerHnoteSource: HnoteSource {
  private let settings: SyncSettings
  private let transport: ApiTransport

  public init(settings: SyncSettings, transport: ApiTransport = URLSessionTransport()) {
    self.settings = settings
    self.transport = transport
  }

  public func snapshot() async throws -> [HnoteDTO] {
    guard let (data, _) = try await get("api/hnotes/sync/snapshot", timeout: 120) else { throw ApiFailure.notFound }
    struct Envelope: Decodable { struct Body: Decodable { var hnotes: [HnoteDTO]? }; var data: Body }
    do { return try ImportDates.decoder().decode(Envelope.self, from: data).data.hnotes ?? [] } catch { throw ApiFailure.badResponse("\(error)") }
  }

  public func data(of blob: HnoteBlob) async throws -> Data? {
    try await get(blob.path, timeout: 300)?.0
  }

  private func get(_ path: String, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse)? {
    guard let base = settings.effectiveBaseURL else { throw ApiFailure.notConfigured }
    guard let url = URL(string: base.absoluteString + "/" + path) else { throw ApiFailure.notConfigured }
    var request = URLRequest(url: url, timeoutInterval: timeout)
    request.httpMethod = "GET"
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
    case 404: return nil
    default: throw ApiFailure.http(response.statusCode, "")
    }
  }
}
