import UIKit
import XCTest
@testable import ravenh

/// The "barriers" fix (canvas feedback round 2): the held-touch recognizers on
/// the canvas recognise alongside the document's pan and pinch, and the
/// finger-follow measurement the gesture matrix relies on.
@MainActor
final class PanGestureTests: XCTestCase {
  func testHeldPressesRecogniseAlongsideTheDocumentPanAndPinch() {
    let scroll = HnoteCanvasScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
    let press = UILongPressGestureRecognizer()
    let delegate = HeldPressYieldsToDocument.shared
    XCTAssertTrue(delegate.gestureRecognizer(press, shouldRecognizeSimultaneouslyWith: scroll.panGestureRecognizer), "a long-press never excludes the document pan")
    if let pinch = scroll.pinchGestureRecognizer {
      XCTAssertTrue(delegate.gestureRecognizer(press, shouldRecognizeSimultaneouslyWith: pinch), "nor the pinch")
    }
    let elsewhere = UIView()
    let other = UIPanGestureRecognizer()
    elsewhere.addGestureRecognizer(other)
    XCTAssertFalse(delegate.gestureRecognizer(press, shouldRecognizeSimultaneouslyWith: other), "only the document's own recognizers")
    let plain = UIScrollView()
    XCTAssertFalse(delegate.gestureRecognizer(press, shouldRecognizeSimultaneouslyWith: plain.panGestureRecognizer), "only the canvas scroll view")
  }

  func testThePagesHeldPressesUseIt() {
    let page = HnotePageView(pageId: "p")
    XCTAssertTrue(page.pasteLongPress?.delegate === HeldPressYieldsToDocument.shared, "the paste long-press yields to the document")
  }

  func testPanFollowIsZeroWhenTheContentTracksTheFinger() {
    var follow = PanFollow()
    let range = CGRect(x: 0, y: 0, width: 0, height: 2000)
    follow.begin(offset: CGPoint(x: 0, y: 100), translation: CGPoint(x: 0, y: -12))
    for i in 1...30 {
      let t = CGPoint(x: 0, y: -12 - CGFloat(i) * 5)
      follow.frame(offset: CGPoint(x: 0, y: 100 + CGFloat(i) * 5), translation: t, range: range)
    }
    XCTAssertEqual(follow.maxInRangeError, 0, accuracy: 0.001)
    XCTAssertEqual(follow.stalls, 0)
  }

  func testPanFollowCatchesAStallAndAClampInsideTheContent() {
    var follow = PanFollow()
    let range = CGRect(x: 0, y: 0, width: 0, height: 2000)
    follow.begin(offset: CGPoint(x: 0, y: 100), translation: .zero)
    follow.frame(offset: CGPoint(x: 0, y: 110), translation: CGPoint(x: 0, y: -10), range: range)
    // A barrier: the finger keeps going, the content stops at 110.
    follow.frame(offset: CGPoint(x: 0, y: 110), translation: CGPoint(x: 0, y: -20), range: range)
    follow.frame(offset: CGPoint(x: 0, y: 110), translation: CGPoint(x: 0, y: -30), range: range)
    XCTAssertEqual(follow.stalls, 2)
    XCTAssertEqual(follow.maxInRangeError, 20, accuracy: 0.001)
  }

  func testPanFollowIgnoresTheRubberBandPastTheRealEdge() {
    var follow = PanFollow()
    let range = CGRect(x: 0, y: 0, width: 0, height: 500)
    follow.begin(offset: CGPoint(x: 0, y: 10), translation: .zero)
    // Past the top edge UIKit's rubber band lags the finger: not a barrier.
    follow.frame(offset: CGPoint(x: 0, y: -15), translation: CGPoint(x: 0, y: 60), range: range)
    XCTAssertEqual(follow.maxInRangeError, 0)
    XCTAssertEqual(follow.stalls, 0)
    // A rebase (window slide / zoom bake) restarts the expectation from there.
    follow.rebase(offset: CGPoint(x: 0, y: 300), translation: CGPoint(x: 0, y: 60))
    follow.frame(offset: CGPoint(x: 0, y: 290), translation: CGPoint(x: 0, y: 70), range: range)
    XCTAssertEqual(follow.maxInRangeError, 0, accuracy: 0.001)
  }
}
