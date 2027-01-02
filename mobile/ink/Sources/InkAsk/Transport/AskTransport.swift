import Foundation

/// One HTTP call of the contract, without its host: the transport knows the base URL.
public struct AskHTTPRequest: Equatable {
  public enum Method: String { case get = "GET", post = "POST" }

  public var method: Method
  public var path: String
  public var query: [String: String]
  public var body: Data?

  public init(method: Method, path: String, query: [String: String] = [:], body: Data? = nil) {
    self.method = method
    self.path = path
    self.query = query
    self.body = body
  }
}

/// The answer to a call that streams: the status, and the body as chunks of bytes as they arrive. The stream ends when the server
/// closes the connection, and throws when the connection breaks.
public struct AskHTTPStream {
  public var status: Int
  public var body: AsyncThrowingStream<Data, Error>

  public init(status: Int, body: AsyncThrowingStream<Data, Error>) {
    self.status = status
    self.body = body
  }
}

/// The network behind the client, so a test can script it. The real one is `URLSessionAskTransport`.
public protocol AskTransport: AnyObject {
  /// Starts a call whose body is read as it arrives (POST /v1/ask, GET /v1/ask/{id}).
  func stream(_ request: AskHTTPRequest) async throws -> AskHTTPStream
  /// A call with a small answer (the results, the outcome, the cancel): its status.
  func send(_ request: AskHTTPRequest) async throws -> Int
}
