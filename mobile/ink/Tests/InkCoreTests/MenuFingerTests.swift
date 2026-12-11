import XCTest
@testable import InkCore

/// A finger that lands on the selection's menu is the menu's while it is alone; a second finger makes both move the page, so a pinch
/// that starts with one finger on the menu zooms (it used to move the selection with the other finger).
final class MenuFingerTests: XCTestCase {
  final class Watcher: TouchArbiterObserver {
    var changes = 0
    func touchArbiterDidChangeRoles(_ arbiter: TouchArbiter) { changes += 1 }
  }

  func testALoneFingerOnTheMenuIsTheMenusAndMovesNothing() {
    let a = TouchArbiter(pencilOnly: true)
    XCTAssertEqual(a.fingerBegan(1, majorRadius: 10, at: 1, position: Vec2(50, 50), onMenu: true), .menu)
    XCTAssertEqual(a.fingers(with: .movement), [])
    XCTAssertEqual(a.fingers(with: .menu), [1])
  }

  func testASecondFingerTurnsTheMenuFingerIntoAMovingOne() {
    for pencilOnly in [true, false] {
      let a = TouchArbiter(pencilOnly: pencilOnly)
      let watcher = Watcher()
      a.observers.add(watcher)
      a.stylusClaim = { _, _ in true }   // the second finger would be the lasso's if the menu finger were not there
      XCTAssertEqual(a.fingerBegan(1, majorRadius: 10, at: 1, position: Vec2(300, 300), onMenu: true), .menu)
      XCTAssertEqual(a.fingerBegan(2, majorRadius: 10, at: 1.05, position: Vec2(100, 100)), .movement, "pencilOnly \(pencilOnly): not the selection's finger")
      XCTAssertEqual(a.role(of: 1), .movement)
      XCTAssertEqual(a.fingers(with: .movement), [1, 2])
      XCTAssertEqual(watcher.changes, 1, "the recognizer is told the menu finger moves the page now")
    }
  }

  func testAMenuFingerWhileAnotherFingerIsDownMovesThePageToo() {
    let a = TouchArbiter(pencilOnly: true)
    XCTAssertEqual(a.fingerBegan(1, majorRadius: 10, at: 1, position: Vec2(10, 10)), .movement)
    XCTAssertEqual(a.fingerBegan(2, majorRadius: 10, at: 1.1, position: Vec2(300, 300), onMenu: true), .movement)
    XCTAssertEqual(a.fingers(with: .movement), [1, 2])
  }

  func testAPalmOrAFingerNearThePencilOnTheMenuStaysIgnored() {
    let a = TouchArbiter(pencilOnly: true)
    XCTAssertEqual(a.fingerBegan(1, majorRadius: 45, at: 1, onMenu: true), .ignored)
    a.pencilBegan(9, at: 2)
    XCTAssertEqual(a.fingerBegan(2, majorRadius: 10, at: 2.1, onMenu: true), .ignored)
  }

  func testOrdinaryFingersBehaveAsBefore() {
    let a = TouchArbiter(pencilOnly: false)
    XCTAssertEqual(a.fingerBegan(1, majorRadius: 10, at: 1), .stylus)
    XCTAssertEqual(a.fingerBegan(2, majorRadius: 10, at: 1.1), .movement)
    XCTAssertEqual(a.role(of: 1), .movement, "the drawing finger joins the pan")
    let b = TouchArbiter(pencilOnly: true)
    b.stylusClaim = { _, _ in true }
    XCTAssertEqual(b.fingerBegan(1, majorRadius: 10, at: 1, position: .zero), .stylus)
    XCTAssertEqual(b.fingerBegan(2, majorRadius: 10, at: 1.1, position: .zero), .movement)
    XCTAssertEqual(b.role(of: 1), .movement)
  }

  /// The pinch fix holds when the pinch starts on the menu: the thumb on the menu presses to 41.6 and then 52 once the index has
  /// landed, and it stays in the pinch (rule 2's palm size, 70); the filter reports both fingers all along.
  func testAPressingThumbThatStartsAPinchOnTheMenuStaysInIt() {
    let a = TouchArbiter(pencilOnly: true)
    let filter = MovementTouchFilter(arbiter: a)
    final class Counter: MovementTouchFilterDelegate {
      var counts: [Int] = []
      var cancels = 0
      func movementTouchFilterDidBegin(_ filter: MovementTouchFilter) {}
      func movementTouchFilter(_ filter: MovementTouchFilter, didSample sample: TouchSample, at time: TimeInterval) { counts.append(sample.count) }
      func movementTouchFilter(_ filter: MovementTouchFilter, didEndAt time: TimeInterval) {}
      func movementTouchFilter(_ filter: MovementTouchFilter, didCancelAt time: TimeInterval) { cancels += 1 }
    }
    let counter = Counter()
    filter.delegate = counter
    filter.now = { 1 }
    filter.began(1, at: Vec2(300, 300), majorRadius: 31.2, time: 1, onMenu: true)
    filter.commit(at: 1)
    XCTAssertEqual(a.role(of: 1), .menu)
    XCTAssertEqual(counter.counts, [], "alone on the menu it moves nothing")
    filter.began(2, at: Vec2(500, 500), majorRadius: 20.8, time: 1.05)
    filter.commit(at: 1.05)
    for (i, r) in [31.2, 41.6, 41.6, 52.0, 62.4].enumerated() {
      filter.moved(1, to: Vec2(300 - Double(i) * 10, 300 - Double(i) * 10), majorRadius: r)
      filter.moved(2, to: Vec2(500 + Double(i) * 10, 500 + Double(i) * 10), majorRadius: 20.8)
      filter.commit(at: 1.1 + Double(i) / 120)
    }
    XCTAssertEqual(a.fingers(with: .movement), [1, 2])
    XCTAssertTrue(counter.counts.allSatisfy { $0 == 2 }, "every sample has both fingers: \(counter.counts)")
    XCTAssertEqual(counter.cancels, 0)
  }
}
