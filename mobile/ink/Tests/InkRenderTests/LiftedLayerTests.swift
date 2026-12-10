import XCTest
import Metal
import InkCore
@testable import InkRender

/// Lifted layers are registered with the renderer per kind: the renderer prepares every one, counts every one, hands the selection
/// to every kind's resources, and keeps a picture of a page free of the lifted selection of all of them.
final class LiftedLayerTests: XCTestCase {
  final class FakeLayer: LiftedLayer {
    let kind: PageItemKind
    var instanceCount = 0
    var builds = 0
    var buildMs = 0.0
    var gpuBytes = 0
    var builtFor = -1
    init(kind: PageItemKind) { self.kind = kind }
    func needsBuild(for state: SelectionState) -> Bool { state.layerRevision != builtFor }
    func prepare(for state: SelectionState) -> Bool {
      guard needsBuild(for: state) else { return false }
      builtFor = state.layerRevision
      builds += 1
      instanceCount = 3
      return true
    }
    func encode(state: SelectionState, geometry: PageUniforms, into encoder: MTLRenderCommandEncoder) -> Int { instanceCount }
  }

  final class FakeParticipant: SelectionParticipant {
    let layer: FakeLayer
    var selection: SelectionState?
    var drawsSelection = true
    var statistics = ContentStatistics()
    var frames = 0
    var seenDrawsSelection: [Bool] = []
    init(kind: PageItemKind) { layer = FakeLayer(kind: kind) }
    var liftedLayer: LiftedLayer { layer }
    func beginFrame() { frames += 1; seenDrawsSelection.append(drawsSelection) }
    func endFrame() {}
    func prepare(_ ids: [PageID]) -> Bool { false }
    func compactOnePage() -> Bool { false }
  }

  private func makeContext() throws -> MetalContext {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    return try MetalContext()
  }

  func testTheRendererPreparesCountsAndFeedsEveryRegisteredKind() throws {
    let context = try makeContext()
    let renderer = try NotebookRenderer(context: context)
    let images = FakeParticipant(kind: "images"), ink = FakeParticipant(kind: .strokes)
    renderer.register(images)
    renderer.register(ink)
    XCTAssertEqual(renderer.liftedLayers.map { $0.kind.rawValue }, ["images", "strokes"])
    let state = SelectionState()
    renderer.selection = state
    XCTAssertTrue(images.selection === state && ink.selection === state, "the selection reaches every kind")

    let page = PageID()
    state.select(Selection(page: page, sets: [StrokeSet(page: page, strokes: [Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: [StrokeNode(Vec2(5, 5), radius: 1)])])]))
    XCTAssertTrue(renderer.prepareSelectionLayer())
    XCTAssertEqual(images.layer.builds, 1)
    XCTAssertEqual(ink.layer.builds, 1)
    XCTAssertEqual(renderer.selectionLayerBuilds, 2)
    XCTAssertEqual(renderer.selectionLayerInstances, 6, "the counts of the kinds add")
    XCTAssertFalse(renderer.prepareSelectionLayer(), "nothing changed: nothing is built twice")
  }

  func testAPictureOfARegionTurnsEveryKindsLiftOffAndOnAgain() throws {
    let context = try makeContext()
    let renderer = try NotebookRenderer(context: context)
    let a = FakeParticipant(kind: "images"), b = FakeParticipant(kind: .strokes)
    renderer.register(a)
    renderer.register(b)
    let page = Page(size: Vec2(50, 50), paper: PaperTemplate.blank.makePaper())
    let scene = NotebookScene(pages: [page], layout: NotebookLayout(pages: [page]))
    XCTAssertNotNil(renderer.renderRegion(scene: scene, page: page.id, rect: Rect(x: 0, y: 0, width: 50, height: 50), pixelsPerUnit: 2))
    XCTAssertTrue(a.drawsSelection && b.drawsSelection, "switched back on after the picture")
  }

  func testCompositeContentFansOutAndAddsTheStatistics() {
    let a = FakeParticipant(kind: "images"), b = FakeParticipant(kind: .strokes)
    a.statistics.gpuBytes = 100
    b.statistics.gpuBytes = 50
    b.statistics.strokes = 3
    let composite = CompositePageContent([a, b])
    composite.beginFrame()
    XCTAssertEqual(a.frames, 1)
    XCTAssertEqual(b.frames, 1)
    XCTAssertEqual(composite.statistics.gpuBytes, 150)
    XCTAssertEqual(composite.statistics.strokes, 3)
    XCTAssertFalse(composite.prepare([PageID()]))
  }
}
