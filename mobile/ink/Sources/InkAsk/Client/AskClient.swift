import Foundation
import InkCore

/// The client of one ask: posts the question as a chat completion, reads the answer as it streams in, and hands each op line to the drawing.
///
/// One request, one response. The answer is server-sent events; the text of the chunks is cut anywhere and is read as lines, one op per line. Closing the connection
/// (`stop()`) is how an ask is cancelled. There is no resume: a connection that breaks, or says nothing for `silenceTimeout`, before the end ends the ask as `dropped`
/// (what was drawn stays, and the question can be asked again); nothing is posted twice on its own, except after a 409 (nothing was accepted then).
///
/// One client is one ask, used once. It runs on the main actor; only the network work happens elsewhere.
@MainActor
public final class AskClient {
  private let transport: AskTransport
  private let configuration: AskClientConfiguration
  private let sink: AskDrawSink
  public let observers = ObserverList<AskClientObserver>()

  public private(set) var phase = AskPhase.idle
  /// The answer's text as it came (op lines and all): what the conversation keeps of this answer.
  public private(set) var answerText = ""
  private var started = false
  private var stopped = false
  private var job: Task<AskEnd, Never>?
  private var opCount = 0
  private var lastActivity = ContinuousClock.now

  /// `sink` is held until `run` returns.
  public init(transport: AskTransport, configuration: AskClientConfiguration = AskClientConfiguration(), sink: AskDrawSink) {
    self.transport = transport
    self.configuration = configuration
    self.sink = sink
  }

  /// Asks, and returns when the answer is over. Every line reaches the sink and the observers while it runs.
  public func run(_ request: AskRequest) async -> AskEnd {
    guard !started else { return .failed(.invalidRequest("this client already ran")) }
    started = true
    setPhase(.working)
    let body: Data
    switch await Self.encode(request, atMost: configuration.maximumBodyBytes) {
    case .success(let data): body = data
    case .failure(let failure): return finish(.failed(failure))
    }
    if stopped { return finish(.stopped) }
    let task = Task { await self.exchange(body) }
    job = task
    let end = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    return finish(end)
  }

  /// The owner closed the ask: nothing more is applied and the connection is closed (which is all the server is told).
  public func stop() {
    stopped = true
    job?.cancel()
  }

  // MARK: Request

  /// Off the main thread: the picture is megabytes of base64.
  private nonisolated static func encode(_ request: AskRequest, atMost limit: Int) async -> Result<Data, AskFailure> {
    guard AskPicture.isAllowed(request.png) else { return .failure(.invalidRequest("the picture of the selection is not a PNG within the limits")) }
    guard let data = try? JSONEncoder().encode(request) else { return .failure(.invalidRequest("the request cannot be encoded")) }
    if data.count > limit { return .failure(.invalidRequest("the request is \(data.count) bytes; at most \(limit)")) }
    return .success(data)
  }

  // MARK: The exchange

  private func exchange(_ body: Data) async -> AskEnd {
    var conflicts = 0
    while true {
      let response: AskHTTPStream
      do {
        response = try await transport.stream(AskHTTPRequest(path: "v1/chat/completions", body: body))
      } catch {
        return stopped || Task.isCancelled ? .stopped : .failed(.unreachable)
      }
      if stopped || Task.isCancelled { return .stopped }
      if response.status == 409 {
        // Nothing was accepted: the conversation is still answering the last question (a closed bar, a drop). Asking again is safe; a moment usually is enough.
        conflicts += 1
        if conflicts > configuration.conflictRetries { return .failed(.rejected(status: 409, message: "still answering the last one")) }
        try? await Task.sleep(nanoseconds: UInt64(configuration.conflictDelay * 1e9))
        if stopped || Task.isCancelled { return .stopped }
        continue
      }
      guard (200..<300).contains(response.status) else {
        return .failed(.rejected(status: response.status, message: await errorText(response.body)))
      }
      lastActivity = .now
      let end = await withTaskGroup(of: AskEnd.self) { group in
        group.addTask { await self.read(response.body) }
        group.addTask { await self.watchForSilence() }
        let first = await group.next() ?? .failed(.dropped)
        group.cancelAll()
        return first
      }
      return stopped || Task.isCancelled ? .stopped : end
    }
  }

  /// The words of an HTTP error: the OpenAI error object's message, or what the body says.
  private func errorText(_ body: AsyncThrowingStream<Data, Error>) async -> String {
    var data = Data()
    do {
      for try await chunk in body {
        data.append(chunk)
        if data.count > 4096 { break }
      }
    } catch {}
    if let json = JSONValue.parse(data), let message = json["error"]?["message"]?.string ?? json["error"]?.string ?? json["message"]?.string { return message }
    return String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Reads until [DONE] (or an error event), or the connection ends or breaks first.
  private func read(_ body: AsyncThrowingStream<Data, Error>) async -> AskEnd {
    var stream = AnswerStream()
    var lines = OpLineReader()
    var finished = false
    func handle(_ items: [AnswerStream.Item]) async -> AskEnd? {
      for item in items {
        switch item {
        case .bubble(let name, let description): emit(.bubble(name: name, description: description))
        case .content(let text):
          answerText += text
          await apply(lines.feed(text))
          if answerText.utf8.count > configuration.maximumAnswerBytes { return .failed(.dropped) }
        case .error(let message): return .failed(.agent(message))
        case .finished: finished = true
        case .done:
          await apply(lines.finish())
          return .finished
        }
      }
      return nil
    }
    do {
      for try await chunk in body {
        lastActivity = .now
        if stopped { return .stopped }
        if let end = await handle(stream.feed(chunk)) { return end }
      }
    } catch {
      return .failed(.dropped)
    }
    if let end = await handle(stream.finish()) { return end }
    // The server closed without [DONE]: fine after its finish_reason, a drop before it.
    guard finished else { return .failed(.dropped) }
    await apply(lines.finish())
    return .finished
  }

  private func watchForSilence() async -> AskEnd {
    let tick = max(configuration.silenceTimeout / 5, 0.01)
    while !Task.isCancelled {
      try? await Task.sleep(nanoseconds: UInt64(tick * 1e9))
      if Task.isCancelled { break }
      if lastActivity.duration(to: .now) > .seconds(configuration.silenceTimeout) { return .failed(.dropped) }
    }
    return .stopped
  }

  // MARK: Lines

  /// One op a turn of the main thread: an answer that comes in one burst must not hold up the pen.
  private func apply(_ lines: [OpLineReader.Line]) async {
    for line in lines {
      apply(line)
      await Task.yield()
    }
  }

  private func apply(_ line: OpLineReader.Line) {
    guard !stopped else { return }
    switch line {
    case .text(let text):
      setPhase(.drawing)
      emit(.text(text.count > configuration.maximumTextLength ? String(text.prefix(configuration.maximumTextLength - 1)) + "…" : text))
    case .op(let given, let op):
      setPhase(.drawing)
      opCount += 1
      guard opCount <= configuration.maximumOps else { return }
      sink.applyDraw(id: given ?? "o\(opCount)", op: op)
      emit(.drew)
    }
  }

  // MARK: Ending

  private func finish(_ end: AskEnd) -> AskEnd {
    let final = stopped ? AskEnd.stopped : end
    if !stopped { setPhase(.ended) } else { phase = .ended }
    emit(.ended(final))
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
