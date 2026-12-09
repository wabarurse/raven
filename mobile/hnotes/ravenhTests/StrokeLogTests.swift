import PencilKit
import UIKit
import XCTest
@testable import ravenh

/// The Debug stroke log the device test is read from (`StrokeLog`).
@MainActor
final class StrokeLogTests: XCTestCase {
  private var host: UIView {
    let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    return window ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 1194))
  }

  private func lastLine() -> String {
    guard let url = StrokeLog.url, let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
    return text.split(separator: "\n").last.map(String.init) ?? ""
  }

  func testAPenStrokeAndAnEraseEachWriteOneLine() throws {
    XCTAssertTrue(StrokeLog.enabled, "tests run the Debug build")
    let page = HnotePageView(pageId: "strokelog")
    page.frame = CGRect(x: 0, y: 0, width: 320, height: 414)
    host.addSubview(page)
    defer { page.removeFromSuperview() }
    page.layoutIfNeeded()
    page.setDisplayScale(2)
    page.beginTestStroke()
    page.appendTestStroke(points: [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 20)])
    page.endTestStroke()
    let pen = lastLine()
    XCTAssertTrue(pen.contains("event=pen"), pen)
    XCTAssertTrue(pen.contains("displayScale=2.000"), pen)
    // appendTestStroke writes 4 page pt × the zoom: 8 canvas pt, 4 page pt.
    XCTAssertTrue(pen.contains("sizeCanvas=8.000/8.000/8.000") && pen.contains("sizePage=4.000/4.000/4.000"), pen)
    for key in ["liveZoom=", "nominal=", "toolSet=", "toolAtLift=", "stale=0", "force=", "correction=", "input="] {
      XCTAssertTrue(pen.contains(key), "\(key) in \(pen)")
    }
    page.setTool("eraser")
    page.setEraser(EraserConfig(mode: .stroke, size: .small))
    page.simulateGesture(.eraser, state: .began, at: CGPoint(x: 100, y: 40))
    page.simulateGesture(.eraser, state: .ended, at: CGPoint(x: 100, y: 40))
    let erase = lastLine()
    XCTAssertTrue(erase.contains("event=erase") && erase.contains("kind=overlay") && erase.contains("mode=stroke"), erase)
    XCTAssertTrue(erase.contains("radiusCanvas=17.000") && erase.contains("radiusPage=8.500"), erase)
  }
}
