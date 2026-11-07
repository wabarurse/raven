import Foundation

struct ApiError: Error, LocalizedError {
  let status: Int
  let message: String
  var errorDescription: String? { message }
}

/// The Go API's `{ "data": T }` envelope over URLSession. Port of
/// shared/notesEngine/src/apiFetch.ts: network failures name the URL so a
/// wrong base URL is obvious, non-2xx replies carry the status and body.
struct ApiClient {
  var session: URLSession = .shared

  private struct Envelope<T: Decodable>: Decodable { let data: T }
  private struct ErrorBody: Decodable { let error: String?; let message: String? }

  func request(_ baseUrl: URL, _ path: String, method: String = "GET", json: Data? = nil) async throws -> Data {
    guard let url = URL(string: baseUrl.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path) else {
      throw ApiError(status: 0, message: "invalid url \(baseUrl)\(path)")
    }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = json
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: request)
    } catch {
      throw ApiError(status: 0, message: "network error for \(url.absoluteString): \(error.localizedDescription)")
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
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
