import Foundation

struct ApiError: Error, LocalizedError {
  let status: Int
  let message: String
  /// The JSON error envelope's `code` (e.g. `UNAUTHORIZED`), when the body had one.
  var code: String?
  /// The server did not answer at all (no route, a timeout, a refused connection): off the tailnet, the usual cause.
  var isNetwork = false
  var errorDescription: String? { message }
}

/// One JSON call to the Go API. The sync engine only ever talks to this, so
/// tests swap in a scripted one and nothing leaves the process.
protocol ApiTransport: Sendable {
  /// Sends `method path` (path starts with `/api/…`) and returns the reply
  /// body of a 2xx, the `{ "data": … }` envelope included; throws `ApiError` otherwise.
  func send(method: String, path: String, body: Data?) async throws -> Data
}

extension ApiTransport {
  /// The envelope's `data`, decoded.
  func fetch<T: Decodable>(_ type: T.Type, _ path: String, method: String = "GET", body: Data? = nil) async throws -> T {
    let data = try await send(method: method, path: path, body: body)
    do {
      return try JSONDecoder().decode(ApiEnvelope<T>.self, from: data).data
    } catch {
      throw ApiError(status: 0, message: "could not decode \(path): \(error.localizedDescription)")
    }
  }
}

private struct ApiEnvelope<T: Decodable>: Decodable { let data: T }

/// The Go API over URLSession. Port of the former TypeScript engine's `apiFetch.ts` +
/// sync/request.ts: the bearer token on every call, a 20 s ceiling so a stuck
/// connection releases the scheduler, network failures name the URL so a
/// wrong base URL is obvious, non-2xx replies carry the status and body.
struct ApiClient: ApiTransport {
  var session: URLSession = .shared
  /// The api token at call time (Settings can change it between calls); nil = send nothing.
  var token: @Sendable () -> String? = { ApiTokenStore.read() }
  /// The API base at call time, no trailing slash.
  var baseUrl: @Sendable () -> String
  var timeout: TimeInterval = 20

  private struct ErrorBody: Decodable { let code: String?; let error: String?; let message: String? }

  func send(method: String, path: String, body: Data?) async throws -> Data {
    let base = baseUrl()
    guard let url = URL(string: base + path) else { throw ApiError(status: 0, message: "invalid url \(base)\(path)") }
    var request = URLRequest(url: url, timeoutInterval: timeout)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for (name, value) in ApiAuth.headers(token: token()) { request.setValue(value, forHTTPHeaderField: name) }
    request.httpBody = body
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: request)
    } catch {
      throw ApiError(status: 0, message: "network error for \(url.absoluteString): \(error.localizedDescription)", isNetwork: true)
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
      if status == 401 { throw ApiError(status: 401, message: ApiAuth.rejectedMessage, code: "UNAUTHORIZED") }
      if let parsed = try? JSONDecoder().decode(ErrorBody.self, from: data), let message = parsed.message ?? parsed.error {
        throw ApiError(status: status, message: message, code: parsed.code)
      }
      let text = String(decoding: data, as: UTF8.self)
      throw ApiError(status: status, message: "\(status) for \(url.absoluteString): \(text.prefix(300))")
    }
    return data
  }
}
