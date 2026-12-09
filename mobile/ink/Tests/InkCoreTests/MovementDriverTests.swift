import XCTest
@testable import InkCore

/// A driver with no physics: the camera is whatever the test sets. It proves the session, the
/// diagnostics and pull-to-add depend on the `MovementDriver` protocol and nothing of the
/// controller (the seam a `UIScrollView`-backed driver would use).
final class ScriptedDriver: MovementDriver {
  var camera: Camera
  var limits: CameraLimits
  var layout: NotebookLayout
  var phase: MovementPhase = .idle
  var bottomOvershoot = 0.0
  let cameraObservers = ObserverList<CameraObserver>()
  let touchObservers = ObserverList<MovementTouchObserver>()
  private(set) var glidedTo: [PageFrame] = []
  private(set) var layouts = 0

  init(layout: NotebookLayout, viewport: Vec2) {
    self.layout = layout
    limits = CameraLimits(layout: layout, viewport: viewport)
    camera = limits.openingCamera
  }

  func show(_ next: Camera) {
    camera = next
    cameraObservers.notify { $0.cameraDidChange(self) }
  }

  func touchesChanged(_ sample: TouchSample, at time: TimeInterval) {
    phase = .touching
    touchObservers.notify { $0.movement(self, didApplyTouchesAt: time) }
  }

  func touchesEnded(at time: TimeInterval) {
    phase = .free
    touchObservers.notify { $0.movement(self, didEndTouchesAt: time, cancelled: false) }
  }

  func touchesCancelled(at time: TimeInterval) {
    phase = .free
    touchObservers.notify { $0.movement(self, didEndTouchesAt: time, cancelled: true) }
  }

  func step(at time: TimeInterval) {}
  func setViewport(_ size: Vec2) { limits = CameraLimits(layout: layout, viewport: size); camera.viewport = size }
  func setLayout(_ layout: NotebookLayout) { self.layout = layout; layouts += 1; limits = CameraLimits(layout: layout, viewport: camera.viewport) }
  func jump(to camera: Camera) { self.camera = limits.clamp(camera) }
  func glide(toTopOf frame: PageFrame) { glidedTo.append(frame) }
}

final class MovementDriverTests: XCTestCase {
  func testSessionRunsOnAnyDriver() {
    var driver: ScriptedDriver?
    let doc = Document(pageCount: 2)
    let session = NotebookSession(document: doc, viewport: Vec2(834, 1194)) { layout, viewport in
      let d = ScriptedDriver(layout: layout, viewport: viewport)
      driver = d
      return d
    }
    guard let driver else { return XCTFail("the factory ran") }
    let somewhere = Camera(centre: Vec2(297.5, 900), zoom: 2, viewport: Vec2(834, 1194))
    driver.show(somewhere)
    XCTAssertEqual(session.diagnostics(frame: FrameStatistics().snapshot(now: 0)).camera, somewhere)

    // Pull-to-add reads only the driver's overshoot and touch callbacks.
    driver.bottomOvershoot = 140
    driver.touchesChanged(TouchSample(centroid: Vec2(400, 500), spread: 0, count: 1), at: 0)
    driver.touchesChanged(TouchSample(centroid: Vec2(400, 500), spread: 0, count: 1), at: 0.3)
    XCTAssertTrue(session.pull.isArmed)
    driver.touchesEnded(at: 0.3)
    XCTAssertEqual(doc.pages.count, 3)
    XCTAssertEqual(driver.layouts, 1, "the new layout reached the driver")
    XCTAssertEqual(driver.glidedTo.map { $0.index }, [2], "and it was asked to go to the new page")
  }

  func testObserversOfACameraSourceAreToldByAnyDriver() {
    final class Count: CameraObserver {
      var n = 0
      func cameraDidChange(_ source: CameraSource) { n += 1 }
    }
    let driver = ScriptedDriver(layout: NotebookLayout(pages: [Page()]), viewport: Vec2(834, 1194))
    let count = Count()
    driver.cameraObservers.add(count)
    driver.show(driver.camera)
    XCTAssertEqual(count.n, 1)
  }
}
