import Foundation

/// One holder at a time across `await`s (FIFO). The pictures are drawn and sent one at a time, whoever asks: the background fill-up or the ask.
final class AsyncMutex {
  private let lock = NSLock()
  private var held = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func withLock<T>(_ body: () async -> T) async -> T {
    await acquire()
    defer { release() }
    return await body()
  }

  private func acquire() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      lock.lock()
      if held {
        waiting.append(continuation)
        lock.unlock()
      } else {
        held = true
        lock.unlock()
        continuation.resume()
      }
    }
  }

  private func release() {
    lock.lock()
    if waiting.isEmpty {
      held = false
      lock.unlock()
    } else {
      let next = waiting.removeFirst()
      lock.unlock()
      next.resume()
    }
  }
}
