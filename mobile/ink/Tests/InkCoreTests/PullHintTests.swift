import XCTest
@testable import InkCore

/// F5: the pull hint arms while the finger rests past the threshold (a resting finger sends no samples).
/// F4: hit tests inflate the stroke by the tool radius.
final class PullHintTests: XCTestCase {
  final class Hint: PullToAddObserver {
    var changes = 0
    func pullToAddDidChange(_ pull: PullToAdd) { changes += 1 }
  }

  final class Clock { var now = 0.0 }
  final class Scheduled { var items: [(TimeInterval, () -> Void)] = [] }

  func makeRig() -> (driver: ScriptedDriver, pull: PullToAdd, hint: Hint, clock: Clock, scheduled: Scheduled) {
    let driver = ScriptedDriver(layout: NotebookLayout(pages: [Page(), Page()]), viewport: Vec2(834, 1194))
    let clock = Clock()
    let scheduled = Scheduled()
    let pull = PullToAdd(driver: driver, clock: { clock.now }, schedule: { delay, work in scheduled.items.append((delay, work)) })
    let hint = Hint()
    pull.observers.add(hint)
    return (driver, pull, hint, clock, scheduled)
  }

  func touch(_ driver: ScriptedDriver, at time: TimeInterval) {
    driver.touchesChanged(TouchSample(centroid: Vec2(400, 500), spread: 0, count: 1), at: time)
  }

  func testAFingerThatRestsPastTheThresholdArmsTheHintWithoutMoving() {
    let rig = makeRig()
    rig.driver.bottomOvershoot = 130
    rig.clock.now = 10
    touch(rig.driver, at: 10)
    XCTAssertFalse(rig.pull.isArmed, "just crossed: the dwell has not passed")
    XCTAssertEqual(rig.scheduled.items.map { $0.0 }, [PullToAdd.dwell], "it asked to be called at the end of the dwell")

    rig.clock.now = 10 + PullToAdd.dwell + 0.01   // the finger has not moved: no more samples
    rig.scheduled.items[0].1()
    XCTAssertTrue(rig.pull.isArmed)
    XCTAssertEqual(rig.hint.changes, 1, "observers are told, so the hint can say release")
  }

  func testPullingBackBeforeTheDwellEndsDoesNotArm() {
    let rig = makeRig()
    rig.driver.bottomOvershoot = 130
    rig.clock.now = 5
    touch(rig.driver, at: 5)
    rig.driver.bottomOvershoot = 20
    rig.clock.now = 5.05
    touch(rig.driver, at: 5.05)
    rig.clock.now = 5.3
    rig.scheduled.items[0].1()
    XCTAssertFalse(rig.pull.isArmed)
  }

  func testALateCallbackAfterTheFingerLiftedDoesNothing() {
    let rig = makeRig()
    rig.driver.bottomOvershoot = 130
    touch(rig.driver, at: 1)
    rig.driver.touchesCancelled(at: 1.05)
    rig.clock.now = 2
    rig.scheduled.items[0].1()
    XCTAssertFalse(rig.pull.isArmed)
  }

  func testHitTestsInflateByTheToolRadius() {
    let stroke = Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: [
      StrokeNode(x: 0, y: 0, r: 0.5), StrokeNode(x: 10, y: 6, r: 3), StrokeNode(x: 20, y: 0, r: 0.5)])
    XCTAssertTrue(StrokeGeometry.touches(stroke, disc: Vec2(10, 12), reach: 8.5), "the edge is nearer than the reach")
    XCTAssertFalse(StrokeGeometry.touches(stroke, disc: Vec2(10, 30), reach: 8.5))
    XCTAssertFalse(StrokeGeometry.touches(stroke, disc: Vec2(10, 12), reach: 0.1))
    XCTAssertTrue(StrokeGeometry.touches(stroke, disc: Vec2(10, 4), reach: 0))
  }
}
