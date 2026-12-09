import Foundation

struct ApiError: Error, LocalizedError {
  let status: Int
  let message: String
  var errorDescription: String? { message }
}

/// The Go API's `{ "data": T }` envelope over URLSession. Port of
/// the former TypeScript notes engine's apiFetch.ts: network failures name the URL so a
/// wrong base URL is obvious, non-2xx replies carry the status and body.
struct ApiClient {
  var session: URLSession = .shared
  /// The api token at call time (Settings can change it between calls); nil = send nothing.
  var token: @Sendable () -> String? = { ApiTokenStore.read() }

  /// `Authorization` for a request to our API (`base`); empty for any other URL.
  func authHeaders(for url: URL, base: URL) -> [String: String] { ApiAuth.headers(token: token(), for: url, base: base) }
  func authHeaders() -> [String: String] { ApiAuth.headers(token: token()) }

  private struct Envelope<T: Decodable>: Decodable { let data: T }
  private struct ErrorBody: Decodable { let error: String?; let message: String? }

  func request(_ baseUrl: URL, _ path: String, method: String = "GET", json: Data? = nil) async throws -> Data {
    guard let url = URL(string: baseUrl.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path) else {
      throw ApiError(status: 0, message: "invalid url \(baseUrl)\(path)")
    }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for (name, value) in authHeaders() { request.setValue(value, forHTTPHeaderField: name) }
    request.httpBody = json
    let data: Data
    let response: URLResponse
    do {
      NetworkGuard.check(request.url)
      (data, response) = try await session.data(for: request)
    } catch {
      throw ApiError(status: 0, message: "network error for \(url.absoluteString): \(error.localizedDescription)")
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
      if status == 401 { throw ApiError(status: 401, message: ApiAuth.rejectedMessage) }
      let text = String(data: data, encoding: .utf8) ?? ""
      if let parsed = try? JSONDecoder().decode(ErrorBody.self, from: data), let message = parsed.message ?? parsed.error {
        throw ApiError(status: status, message: message)
      }
      throw ApiError(status: status, message: "\(status) for \(url.absoluteString): \(text.prefix(300))")
    }
    return data
  }

  func fetch<T: Decodable>(_ type: T.Type, _ baseUrl: URL, _ path: String, method: String = "GET", json: Data? = nil) async throws -> T {
    let data = try await request(baseUrl, path, method: method, json: json)
    do {
      return try JSONDecoder().decode(Envelope<T>.self, from: data).data
    } catch {
      throw ApiError(status: 0, message: "could not decode \(path): \(error.localizedDescription)")
    }
  }
}
