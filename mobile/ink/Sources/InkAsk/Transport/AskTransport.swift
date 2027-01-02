import Foundation

/// The one HTTP call of the contract, without its host: the transport knows the base URL.
public struct AskHTTPRequest: Equatable {
  public var path: String
  public var body: Data

  public init(path: String, body: Data) {
    self.path = path
    self.body = body
  }
}

/// The answer to the call: the status, and the body as chunks of bytes as they arrive. The stream ends when the server closes the connection, and throws when the
/// connection breaks. Cancelling the task that reads it closes the connection.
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
  func stream(_ request: AskHTTPRequest) async throws -> AskHTTPStream
}
