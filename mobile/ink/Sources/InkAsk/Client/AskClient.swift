import Foundation
import InkCore

/// The client of one ask: posts the question, reads the answer as it streams in, and hands each draw line to the drawing.
///
/// - Lines are NDJSON, cut at newlines on the bytes (`NDJSONSplitter`), so a chunk may end anywhere.
/// - A dropped connection (an error, a stream that ends before `done`, no line for `pingTimeout`) is resumed with `GET ?after=N`
///   after a backoff (N may be 0), once the server has accepted the ask (a 2xx to the POST). A POST that got no answer is posted again
///   (same id: the server does not ask twice).
/// - A line is applied once: `n` at or below the last applied is skipped, and so is a draw or need id already seen. A hole in `n`
///   makes it resume from the last applied line; a hole that is still there after that is accepted (the server does not have it).
/// - Draw results go back in a batch every `resultInterval`; a need is answered through `PageImageProvider`.
/// - `stop()` ends it on this side at once (nothing more is applied); `cancel()` also tells the server.
///
/// The sink and the page pictures are held until the ask is over. One client is one ask, used once. It runs on the main actor; only the network work happens elsewhere.
@MainActor
public final class AskClient {
  private enum ConnectionOutcome: Equatable {
    case finished(AskEnd)
    case dropped
    case gap
    case dead
  }

  private let transport: AskTransport
  private let configuration: AskClientConfiguration
  private var sink: AskDrawSink?
  private var pageImages: PageImageProvider?
  public let observers = ObserverList<AskClientObserver>()

  private var askID: String?
  private var started = false
  public private(set) var phase = AskPhase.idle
  private var accepted = false
  /// Why the server did not take the last request (a 503), when it said so itself.
  private var refusal: String?
  private var stopped = false
  private var job: Task<AskEnd, Never>?
  private var needTasks: [Task<Void, Never>] = []

  private var lastApplied = 0
  private var progressed = false
  private var gapResumedFrom: Int?
  private var seenDraws = Set<String>()
  private var seenNeeds = Set<String>()
  private var opCount = 0
  private var pendingResults: [DrawResult] = []
  private var lastActivity = ContinuousClock.now

  public init(transport: AskTransport, configuration: AskClientConfiguration = AskClientConfiguration(), sink: AskDrawSink, pageImages: PageImageProvider? = nil) {
    self.transport = transport
    self.configuration = configuration
    self.sink = sink
    self.pageImages = pageImages
  }

  public var lastAppliedLine: Int { lastApplied }

  /// Asks, and returns when the answer is over. Every line reaches `sink` and the observers while it runs.
  public func run(_ request: AskRequest) async -> AskEnd {
    guard !started else { return .failed(.invalidRequest("this client already ran")) }
    started = true
    askID = request.id
    setPhase(.working)
    let body: Data
    switch await Self.encodeChecked(request, maximumBytes: configuration.maximumBodyBytes) {
    case .success(let data): body = data
    case .failure(let failure): return finish(.failed(failure))
    }
    if stopped { return finish(.stopped) }
    let task = Task { await self.loop(body: body, id: request.id) }
    job = task
    let end = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    return finish(end)
  }

  /// Ends the ask on this side: nothing more is applied, the connection is closed. The server is not told (see `cancel()`).
  public func stop() {
    stopped = true
    job?.cancel()
    for task in needTasks { task.cancel() }
  }

  /// The owner closed the ask: stops at once, then tells the server (POST /cancel; best effort, the agent may still be running).
  public func cancel() async {
    stop()
    guard let id = askID else { return }
    _ = try? await transport.send(AskHTTPRequest(method: .post, path: "v1/ask/\(id)/cancel"))
  }

  /// Tells the server whether the drawing was kept (POST /outcome); false when it could not.
  @discardableResult
  public func sendOutcome(kept: Bool) async -> Bool {
    guard let id = askID, let body = try? JSONEncoder().encode(OutcomeBody(kept: kept)) else { return false }
    guard let status = try? await transport.send(AskHTTPRequest(method: .post, path: "v1/ask/\(id)/outcome", body: body)) else { return false }
    return (200..<300).contains(status)
  }

  // MARK: Request

  /// Off the main thread: megabytes of base64.
  private nonisolated static func encodeChecked(_ request: AskRequest, maximumBytes: Int) async -> Result<Data, AskFailure> {
    guard AskPicture.isAllowed(request.selection.png) else {
      return .failure(.invalidRequest("the picture of the selection is not a PNG of at most \(AskPicture.maximumSide) px and \(AskPicture.maximumPNGBytes) bytes"))
    }
    guard let data = try? JSONEncoder().encode(request), data.count <= maximumBytes else { return .failure(.invalidRequest("the question is too large to send")) }
    return .success(data)
  }

  // MARK: The connection loop

  private func loop(body: Data, id: String) async -> AskEnd {
    let flusher = Task { await self.flushLoop(id: id) }
    defer {
      flusher.cancel()
      for task in needTasks { task.cancel() }
    }
    var failures = 0
    while true {
      if stopped || Task.isCancelled { return .stopped }
      let call = !accepted
        ? AskHTTPRequest(method: .post, path: "v1/ask", body: body)
        : AskHTTPRequest(method: .get, path: "v1/ask/\(id)", query: ["after": String(lastApplied)])
      progressed = false
      let outcome = await connect(call)
      if stopped || Task.isCancelled { return .stopped }
      switch outcome {
      case .finished(let end):
        flusher.cancel()
        await flusher.value
        await flushResults(id: id, limit: configuration.finalFlushTimeout)
        return end
      case .gap:
        failures = 0
      case .dropped, .dead:
        failures = progressed ? 0 : failures + 1
      }
      if failures > (accepted ? configuration.maximumFailedAttempts : configuration.maximumFailedPosts) {
        return .failed(refusal.map { .unavailable(message: $0) } ?? .unreachable)
      }
      emit(.reconnecting(attempt: max(failures, 1)))
      let delay = outcome == .gap ? 0 : configuration.backoff(afterFailures: max(failures - 1, 0))
      if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
    }
  }

  private func connect(_ call: AskHTTPRequest) async -> ConnectionOutcome {
    refusal = nil
    // A host that is asleep answers nothing at all, not even a refusal.
    let transport = transport
    guard let response = await withTimeout(configuration.pingTimeout, { try? await transport.stream(call) }) else { return .dropped }
    if stopped { return .dropped }
    switch response.status {
    case 200..<300:
      accepted = true
      emit(.connected)
      return await consume(response.body)
    case 404 where call.method == .get:
      return .finished(.failed(.answerLost))
    case 503:
      let message = await errorText(response.body)
      refusal = message.isEmpty ? nil : message
      return .dropped
    case 408, 429, 500..<600:
      // 502 and 504 are `tailscale serve` while the plugin reloads.
      return .dropped
    default:
      let message = await errorText(response.body)
      return .finished(.failed(.rejected(status: response.status, message: message)))
    }
  }

  private func errorText(_ body: AsyncThrowingStream<Data, Error>) async -> String {
    let data = await withTimeout(configuration.pingTimeout) {
      var data = Data()
      do {
        for try await chunk in body where data.count <= 2048 { data.append(chunk) }
      } catch {}
      return data
    } ?? Data()
    if let json = JSONValue.parse(data), let message = json["error"]?.string ?? json["message"]?.string { return message }
    return String(decoding: data.prefix(300), as: UTF8.self)
  }

  /// Reads lines until the answer ends, the stream does, or the server goes quiet.
  private func consume(_ body: AsyncThrowingStream<Data, Error>) async -> ConnectionOutcome {
    lastActivity = .now
    return await withTaskGroup(of: ConnectionOutcome.self) { group in
      group.addTask { await self.read(body) }
      group.addTask { await self.watchForSilence() }
      let first = await group.next() ?? .dropped
      group.cancelAll()
      return first
    }
  }

  private func read(_ body: AsyncThrowingStream<Data, Error>) async -> ConnectionOutcome {
    var splitter = NDJSONSplitter()
    do {
      for try await chunk in body {
        for line in splitter.feed(chunk) {
          if let outcome = process(line) { return outcome }
        }
      }
    } catch {
      return .dropped
    }
    if let tail = splitter.finish(), let outcome = process(tail) { return outcome }
    return .dropped
  }

  private func watchForSilence() async -> ConnectionOutcome {
    let tick = max(configuration.pingTimeout / 5, 0.01)
    while !Task.isCancelled {
      try? await Task.sleep(nanoseconds: UInt64(tick * 1e9))
      if Task.isCancelled { break }
      if lastActivity.duration(to: .now) > .seconds(configuration.pingTimeout) { return .dead }
    }
    return .dropped
  }

  // MARK: Lines

  private func process(_ data: Data) -> ConnectionOutcome? {
    guard let line = AskLine.parse(data) else { return nil }
    lastActivity = .now
    if stopped { return .dropped }
    if case .ping = line.payload { return nil }
    guard let n = line.n, n > lastApplied else { return nil }
    if n > lastApplied + 1 {
      if gapResumedFrom != lastApplied {
        gapResumedFrom = lastApplied
        return .gap
      }
    }
    lastApplied = n
    progressed = true
    return apply(line.payload)
  }

  private func apply(_ payload: AskLine.Payload) -> ConnectionOutcome? {
    switch payload {
    case .queued(let ahead):
      if phase != .drawing { setPhase(ahead > 0 ? .queued(ahead: ahead) : .working) }
    case .start:
      if phase != .drawing { setPhase(.working) }
    case .text(let text):
      setPhase(.drawing)
      emit(.text(text))
    case .draw(let id, let op):
      setPhase(.drawing)
      draw(id: id, op: op)
    case .need(let need):
      answer(need)
    case .done(let cancelled):
      return .finished(cancelled ? .cancelledByServer : .finished)
    case .error(let message):
      return .finished(.failed(.agent(message)))
    case .ping, .unknown:
      break
    }
    return nil
  }

  private func draw(id: String, op: AskOp) {
    guard seenDraws.insert(id).inserted else { return }
    opCount += 1
    let applied = opCount <= configuration.maximumOps ? sink?.applyDraw(id: id, op: op) : nil
    let result = applied ?? .failed(id: id, .invalid)
    pendingResults.append(result)
    emit(.drew(result))
  }

  // MARK: Results

  private func flushLoop(id: String) async {
    while !Task.isCancelled {
      try? await Task.sleep(nanoseconds: UInt64(configuration.resultInterval * 1e9))
      if Task.isCancelled { return }
      await flushResults(id: id)
    }
  }

  /// What the agent is told about its draws with the next question, so the results still go after the last line.
  private func flushResults(id: String, limit: TimeInterval) async {
    await withTimeout(limit) { await self.flushResults(id: id) }
  }

  private func flushResults(id: String) async {
    guard !pendingResults.isEmpty, !stopped else { return }
    let batch = pendingResults
    pendingResults.removeAll()
    let delivered: Bool
    if let body = try? JSONEncoder().encode(DrawBatch(draws: batch)),
       let status = try? await transport.send(AskHTTPRequest(method: .post, path: "v1/ask/\(id)/result", body: body)) {
      delivered = (200..<300).contains(status)
    } else {
      delivered = false
    }
    if !delivered {
      pendingResults.insert(contentsOf: batch, at: 0)
      if pendingResults.count > configuration.maximumOps { pendingResults.removeFirst(pendingResults.count - configuration.maximumOps) }
    }
  }

  // MARK: Needs

  private func answer(_ need: NeedRequest) {
    guard seenNeeds.insert(need.id).inserted, let id = askID else { return }
    emit(.pageRequested(need))
    // One at a time: a picture is megabytes, and the server decides how many it asks for.
    let previous = needTasks.last
    needTasks.append(Task {
      await previous?.value
      await self.reply(to: need, ask: id)
    })
  }

  private func reply(to need: NeedRequest, ask id: String) async {
    guard !stopped, !Task.isCancelled else { return }
    var images: [PageImage]?
    if let provider = pageImages {
      var pages: [Int] = []
      for page in need.pages where !pages.contains(page) && pages.count < (need.kind == .overview ? 12 : 4) { pages.append(page) }
      let pictures = need.kind == .overview ? 1 : max(pages.count, 1)
      let asked = PageNeed(kind: need.kind, pages: pages, width: min(max(need.width, 100), AskPicture.maximumSide),
                           maximumPNGBytes: min(AskPicture.maximumPNGBytes, (configuration.maximumBodyBytes - 64 * 1024) / pictures / 4 * 3))
      images = await withTimeout(configuration.needTimeout) { try? await provider.images(for: asked) }
    }
    guard let body = await Self.encodeReply(to: need.id, images, maximumBytes: configuration.maximumBodyBytes) else { return }
    for _ in 0..<2 where !stopped && !Task.isCancelled {
      if let status = try? await transport.send(AskHTTPRequest(method: .post, path: "v1/ask/\(id)/result", body: body)), (200..<300).contains(status) { return }
    }
  }

  private nonisolated static func encodeReply(to id: String, _ images: [PageImage]?, maximumBytes: Int) async -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    if let images, !images.isEmpty, images.allSatisfy({ AskPicture.isAllowed($0.png) }),
       let body = try? encoder.encode(NeedResult(id: id, ok: true, images: images, error: nil)), body.count <= maximumBytes { return body }
    return try? JSONEncoder().encode(NeedResult(id: id, ok: false, images: nil, error: "the page is not available"))
  }

  @discardableResult
  private func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async -> T?) async -> T? {
    await withTaskGroup(of: T?.self) { group in
      group.addTask { await work() }
      group.addTask {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }

  // MARK: Ending

  private func finish(_ end: AskEnd) -> AskEnd {
    let final = stopped ? AskEnd.stopped : end
    if !stopped { setPhase(.ended) } else { phase = .ended }
    emit(.ended(final))
    sink = nil
    pageImages = nil
    return final
  }

  private func setPhase(_ new: AskPhase) {
    guard new != phase else { return }
    phase = new
    emit(.phase(new))
  }

  private func emit(_ event: AskEvent) {
    guard !stopped || event == .ended(.stopped) else { return }
    observers.notify { $0.askClient(self, didEmit: event) }
  }
}
