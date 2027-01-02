import Foundation

/// The contract over URLSession: `bytes(for:)` gives the body as it arrives, so the client reads a line as soon as the server has written it.
public final class URLSessionAskTransport: AskTransport {
  public let baseURL: URL
  private let session: URLSession
  private let ownsSession: Bool

  /// `baseURL` is the server's address (the owner's orca over the tailnet). The session never times a quiet stream out (an hour without a byte, a day in all:
  /// the client watches the pings itself).
  public init(baseURL: URL, session: URLSession? = nil) {
    self.baseURL = baseURL
    ownsSession = session == nil
    if let session {
      self.session = session
    } else {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.timeoutIntervalForRequest = 60 * 60
      configuration.timeoutIntervalForResource = 60 * 60 * 24
      configuration.waitsForConnectivity = false
      self.session = URLSession(configuration: configuration)
    }
  }

  /// A session lives until it is told to end, whoever let go of it.
  deinit { if ownsSession { session.finishTasksAndInvalidate() } }

  public func stream(_ request: AskHTTPRequest) async throws -> AskHTTPStream {
    let urlRequest = try makeRequest(request, accept: "application/x-ndjson")
    let (bytes, response) = try await session.bytes(for: urlRequest)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    let body = AsyncThrowingStream<Data, Error> { continuation in
      let pump = Task {
        var chunk = Data()
        do {
          for try await byte in bytes {
            chunk.append(byte)
            if byte == 0x0A || chunk.count >= 4096 {
              continuation.yield(chunk)
              chunk.removeAll(keepingCapacity: true)
            }
          }
          if !chunk.isEmpty { continuation.yield(chunk) }
          continuation.finish()
        } catch {
          if !chunk.isEmpty { continuation.yield(chunk) }
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in pump.cancel() }
    }
    return AskHTTPStream(status: status, body: body)
  }

  public func send(_ request: AskHTTPRequest) async throws -> Int {
    var urlRequest = try makeRequest(request, accept: "application/json")
    urlRequest.timeoutInterval = 30
    let (_, response) = try await session.data(for: urlRequest)
    return (response as? HTTPURLResponse)?.statusCode ?? 0
  }

  private func makeRequest(_ request: AskHTTPRequest, accept: String) throws -> URLRequest {
    guard var components = URLComponents(url: baseURL.appendingPathComponent(request.path), resolvingAgainstBaseURL: false) else {
      throw URLError(.badURL)
    }
    if !request.query.isEmpty {
      components.queryItems = request.query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    }
    guard let url = components.url else { throw URLError(.badURL) }
    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = request.method.rawValue
    urlRequest.setValue(accept, forHTTPHeaderField: "Accept")
    if let body = request.body {
      urlRequest.httpBody = body
      urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    return urlRequest
  }
}
