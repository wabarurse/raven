import Foundation

/// The contract over URLSession: `bytes(for:)` gives the body as it arrives, so the client reads a chunk as soon as the server has written it.
public final class URLSessionAskTransport: AskTransport {
  public let baseURL: URL
  private let session: URLSession

  /// `baseURL` is the agent's address (the owner's orca over the tailnet). A server that does not answer, or stops in the middle, for a minute is given up;
  /// once the answer streams, the client watches the silence itself, more closely.
  public init(baseURL: URL) {
    self.baseURL = baseURL
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 60
    configuration.timeoutIntervalForResource = 60 * 60 * 24
    configuration.waitsForConnectivity = false
    session = URLSession(configuration: configuration)
  }

  deinit { session.finishTasksAndInvalidate() }   // a session lives until it is told

  /// The picture goes to the address the owner set and nowhere else, whatever that server says.
  private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
      completionHandler(nil)
    }
  }

  public func stream(_ request: AskHTTPRequest) async throws -> AskHTTPStream {
    var urlRequest = URLRequest(url: baseURL.appendingPathComponent(request.path))
    urlRequest.httpMethod = "POST"
    urlRequest.httpBody = request.body
    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    let (bytes, response) = try await session.bytes(for: urlRequest, delegate: NoRedirects())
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
}
