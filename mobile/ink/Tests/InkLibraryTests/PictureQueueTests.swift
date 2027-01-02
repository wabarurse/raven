import XCTest
@testable import InkLibrary

/// The queue's order and its retry waits, as tables.
final class PictureQueueTests: XCTestCase {
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))! }
  func day(_ n: Int) -> Date { t0.addingTimeInterval(Double(n) * 86_400) }

  func testOrder() {
    // (notebook, priority, edited day) in the order they were asked; the expected order they come out.
    let asked: [(Int, PicturePriority, Int)] = [(1, .backfill, 5), (2, .afterPush, 1), (3, .backfill, 9), (4, .requested, 0), (5, .afterPush, 3), (6, .afterPush, 3)]
    var queue = PictureQueue()
    for (n, priority, edited) in asked { queue.enqueue(id(n), priority: priority, rank: day(edited), now: t0) }
    var out: [Int] = []
    while let entry = queue.next(now: t0, allowed: { _ in true }) { out.append(asked.first { id($0.0) == entry.notebook }!.0) }
    XCTAssertEqual(out, [4, 5, 6, 2, 3, 1], "who waits first, then fresh pushes (newest edit first, the earlier ask among equals), then the fill-up newest first")
  }

  func testAnAskedNotebookIsInTheQueueOnceAndKeepsTheMoreUrgentKind() {
    var queue = PictureQueue()
    queue.enqueue(id(1), priority: .backfill, rank: day(1), now: t0)
    queue.enqueue(id(1), priority: .afterPush, rank: day(1), now: t0)
    queue.enqueue(id(1), priority: .backfill, rank: day(1), now: t0)
    XCTAssertEqual(queue.count, 1)
    XCTAssertEqual(queue.next(now: t0, allowed: { _ in true })?.priority, .afterPush)
  }

  func testTheConditionsDecideWhichKindsMayRun() {
    var queue = PictureQueue()
    queue.enqueue(id(1), priority: .backfill, rank: day(1), now: t0)
    queue.enqueue(id(2), priority: .afterPush, rank: day(0), now: t0)
    XCTAssertEqual(queue.next(now: t0, allowed: { $0 != .afterPush })?.notebook, id(1))
    XCTAssertNil(queue.next(now: t0, allowed: { $0 == .requested }))
    XCTAssertEqual(queue.count, 1)
  }

  func testRetryWaits() {
    let table: [(failures: Int, wait: TimeInterval)] = [(1, 30), (2, 120), (3, 480), (4, 1920), (5, 7680), (6, 21_600), (9, 21_600)]
    for (failures, wait) in table { XCTAssertEqual(PictureQueue.delay(afterFailures: failures), wait, "after \(failures) failures") }

    var queue = PictureQueue()
    queue.enqueue(id(1), priority: .afterPush, rank: day(1), now: t0)
    let entry = queue.next(now: t0, allowed: { _ in true })!
    queue.failed(entry, now: t0)
    XCTAssertNil(queue.next(now: t0.addingTimeInterval(29), allowed: { _ in true }), "not before the wait is over")
    XCTAssertEqual(queue.earliestDue, t0.addingTimeInterval(30))
    let again = queue.next(now: t0.addingTimeInterval(30), allowed: { _ in true })!
    queue.failed(again, now: t0.addingTimeInterval(30))
    XCTAssertEqual(queue.earliestDue, t0.addingTimeInterval(30 + 120), "the second wait is longer")
    _ = queue.next(now: t0.addingTimeInterval(1000), allowed: { _ in true })   // the third try goes through
    queue.finished(id(1))
    queue.enqueue(id(1), priority: .afterPush, rank: day(1), now: t0)
    let fresh = queue.next(now: t0, allowed: { _ in true })!
    queue.failed(fresh, now: t0)
    XCTAssertEqual(queue.earliestDue, t0.addingTimeInterval(30), "a finished notebook starts over")
  }

  func testAPostponedNotebookWaitsWithoutCountingAgainstIt() {
    var queue = PictureQueue()
    queue.enqueue(id(1), priority: .afterPush, rank: day(1), now: t0)
    let entry = queue.next(now: t0, allowed: { _ in true })!
    queue.postpone(entry, until: t0.addingTimeInterval(5))
    XCTAssertNil(queue.next(now: t0, allowed: { _ in true }))
    let back = queue.next(now: t0.addingTimeInterval(5), allowed: { _ in true })!
    queue.failed(back, now: t0.addingTimeInterval(5))
    XCTAssertEqual(queue.earliestDue, t0.addingTimeInterval(35), "the first real failure waits 30 s")
  }

  func testTheFillUpsProgressIsTheNewestNotebookStillWaiting() {
    var queue = PictureQueue()
    for n in 1...3 { queue.enqueue(id(n), priority: .backfill, rank: day(n), now: t0) }
    XCTAssertEqual(queue.newestWaitingBackfill, day(3))
    _ = queue.next(now: t0, allowed: { _ in true })   // the newest goes
    XCTAssertEqual(queue.newestWaitingBackfill, day(2))
    _ = queue.next(now: t0, allowed: { _ in true }); _ = queue.next(now: t0, allowed: { _ in true })
    XCTAssertNil(queue.newestWaitingBackfill)
    XCTAssertFalse(queue.hasBackfill)
  }
}
