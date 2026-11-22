import XCTest

/// The loopback stand-in for the Go API that `scripts/test.mjs` starts for a
/// UI run (`scripts/fake-api.mjs`, in memory): tests seed it, launch the app
/// against it and read back what the app pushed. Never a real server.
enum FakeApi {
  /// `http://127.0.0.1:<port>`, from `TEST_RUNNER_RAVEN_FAKE_API`.
  static var url: String? { ProcessInfo.processInfo.environment["RAVEN_FAKE_API"] }

  /// The fake API's address, or a skip when the tests were not started by `scripts/test.mjs`.
  static func require() throws -> String {
    guard let url, url.hasPrefix("http://127.0.0.1:") else {
      throw XCTSkip("no loopback fake API: run through `npm run test:ravennotes` (scripts/test.mjs starts it)")
    }
    return url
  }

  @discardableResult
  private static func call(_ method: String, _ path: String, body: Data? = nil) throws -> [String: Any] {
    var request = URLRequest(url: URL(string: try require() + path)!, timeoutInterval: 10)
    request.httpMethod = method
    request.httpBody = body
    var result: Result<[String: Any], Error> = .failure(URLError(.timedOut))
    let done = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { data, _, error in
      if let error { result = .failure(error) } else {
        let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        result = .success(json?["data"] as? [String: Any] ?? [:])
      }
      done.signal()
    }.resume()
    done.wait()
    return try result.get()
  }

  static func reset() throws { try call("POST", "/__reset") }

  /// Upsert rows as if another device had pushed them.
  static func seed(notes: [[String: Any]] = [], files: [[String: Any]] = []) throws {
    try call("POST", "/__seed", body: try JSONSerialization.data(withJSONObject: ["notes": notes, "files": files]))
  }

  /// The demo notes (`scripts/demo-seed.json`).
  static func seedDemo() throws {
    guard let path = ProcessInfo.processInfo.environment["RAVEN_SEED"], let data = FileManager.default.contents(atPath: path) else {
      throw XCTSkip("no seed file: run through scripts/test.mjs")
    }
    try call("POST", "/__seed", body: data)
  }

  static func configure(_ config: [String: Any]) throws {
    try call("POST", "/__config", body: try JSONSerialization.data(withJSONObject: config))
  }

  static func notes() throws -> [[String: Any]] { try call("GET", "/__state")["notes"] as? [[String: Any]] ?? [] }
  static func files() throws -> [[String: Any]] { try call("GET", "/__state")["files"] as? [[String: Any]] ?? [] }
  static func requests() throws -> [[String: Any]] { try call("GET", "/__state")["requests"] as? [[String: Any]] ?? [] }

  /// Wait until the server holds a note that satisfies `match` (the app pushes after a short debounce).
  static func waitForNote(_ timeout: TimeInterval = 12, file: StaticString = #filePath, line: UInt = #line, where match: ([String: Any]) -> Bool) throws -> [String: Any] {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let found = try notes().first(where: match) { return found }
      Thread.sleep(forTimeInterval: 0.3)
    }
    XCTFail("the server never received the expected note. it holds: \(try notes().map { "\($0["title"] ?? ""): \($0["content"] ?? "")" })", file: file, line: line)
    return [:]
  }
}

/// `RAVEN_SHOTS_DIR=<dir>` (through scripts/test.mjs): the UI tests also save
/// screenshots there, for looking at the app next to the Capacitor one.
enum Shots {
  static func save(_ name: String) {
    guard let dir = ProcessInfo.processInfo.environment["RAVEN_SHOTS_DIR"], !dir.isEmpty else { return }
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
  }
}
