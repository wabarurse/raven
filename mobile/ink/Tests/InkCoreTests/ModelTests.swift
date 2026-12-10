import XCTest
@testable import InkCore

final class ModelTests: XCTestCase {
  func testIntervalClampAndOvershoot() {
    let i = Interval(10, 20)
    XCTAssertEqual(i.clamp(5), 10)
    XCTAssertEqual(i.clamp(25), 20)
    XCTAssertEqual(i.clamp(15), 15)
    XCTAssertEqual(i.overshoot(4), -6)
    XCTAssertEqual(i.overshoot(23), 3)
    XCTAssertEqual(i.overshoot(12), 0)
    XCTAssertTrue(Interval(point: 3).isPoint)
  }

  func testLayoutOfNPagesStacksAndPads() {
    for n in [1, 2, 5, 40] {
      let layout = NotebookLayout(pages: (0..<n).map { _ in Page() })
      XCTAssertEqual(layout.frames.count, n)
      XCTAssertEqual(layout.frames[0].rect.minY, layout.metrics.topPadding)
      for i in 1..<max(n, 1) where i < n {
        XCTAssertEqual(layout.frames[i].rect.minY - layout.frames[i - 1].rect.maxY, layout.metrics.pageGap, accuracy: 1e-9)
      }
      let expectedHeight = layout.metrics.topPadding + Double(n) * PageSize.letter.y + Double(n - 1) * layout.metrics.pageGap + layout.metrics.bottomPadding
      XCTAssertEqual(layout.content.height, expectedHeight, accuracy: 1e-9)
      XCTAssertEqual(layout.content.width, PageSize.letter.x)
    }
  }

  func testNarrowerPagesAreCentredOnTheWidest() {
    let narrow = Page(size: Vec2(300, 400))
    let layout = NotebookLayout(pages: [Page(), narrow])
    XCTAssertEqual(layout.frames[1].rect.minX, (612 - 300) / 2, accuracy: 1e-9)
    XCTAssertEqual(layout.content.width, 612)
  }

  func testVisibleFramesFindsOnlyTheOnesInView() {
    let layout = NotebookLayout(pages: (0..<1000).map { _ in Page() })
    let f = layout.frames[500].rect
    let view = Rect(x: 0, y: f.minY + 10, width: 612, height: 100)
    let visible = layout.visibleFrames(in: view)
    XCTAssertEqual(visible.map(\.index), [500])
    let straddling = layout.visibleFrames(in: Rect(x: 0, y: f.maxY - 5, width: 612, height: 40))
    XCTAssertEqual(straddling.map(\.index), [500, 501])
    XCTAssertTrue(layout.visibleFrames(in: Rect(x: 0, y: -500, width: 612, height: 100)).isEmpty)
    XCTAssertTrue(layout.visibleFrames(in: Rect(x: 0, y: layout.content.maxY + 10, width: 612, height: 100)).isEmpty)
  }

  func testDocumentAddPageNotifiesObserversAndCopiesPaper() {
    final class Spy: DocumentObserver {
      var changes: [DocumentChange] = []
      func document(_ document: Document, didChange change: DocumentChange) { changes.append(change) }
    }
    let doc = Document(pageCount: 2, template: .blank)
    let spy = Spy()
    doc.observers.add(spy)
    let page = doc.addPage()
    XCTAssertEqual(doc.pages.count, 3)
    XCTAssertEqual(spy.changes, [.pageAdded(index: 2)])
    XCTAssertEqual(page.paper, PaperTemplate.blank.makePaper())
  }

  func testObserversAreWeak() {
    final class Obs: CameraObserver { func cameraDidChange(_ source: CameraSource) {} }
    let list = ObserverList<CameraObserver>()
    var obs: Obs? = Obs()
    list.add(obs!)
    list.add(obs!)
    XCTAssertEqual(list.count, 1)
    obs = nil
    XCTAssertEqual(list.count, 0)
  }

  func testPaperTemplates() {
    XCTAssertEqual(PaperTemplate.blank.makePaper().ruling, .none)
    if case .grid(let spacing, _, _) = PaperTemplate.grid.makePaper().ruling {
      XCTAssertEqual(PageSize.letter.x / spacing, 37.4, accuracy: 1e-9)
    } else {
      XCTFail("grid template has a grid ruling")
    }
  }
}
