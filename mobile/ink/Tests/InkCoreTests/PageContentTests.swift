import XCTest
@testable import InkCore

/// The page-content context: page items and commands reach the notebook only through it, so a kind of item with a store of its own
/// (images) needs no change to the selection, the commands or the clipboard, and a test can pass a context that watches.
final class PageContentTests: XCTestCase {
  /// A context that counts how often its strokes are asked for.
  final class CountingContent: PageContent {
    let inner: StrokeStore
    let images = ImageStore()
    var accesses = 0
    init(_ inner: StrokeStore) { self.inner = inner }
    var strokes: StrokeStore { accesses += 1; return inner }
  }

  private func line(_ store: StrokeStore, y: Double) -> Stroke {
    Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(Vec2(20, y), radius: 1.5), to: StrokeNode(Vec2(60, y), radius: 1.5)))
  }

  func testTheControllerReachesTheStrokesOnlyThroughTheContext() {
    let document = Document(pageCount: 1)
    let layout = NotebookLayout(document: document)
    let store = StrokeStore()
    let content = CountingContent(store)
    let commands = CommandStack(content: content)
    let controller = SelectionController(content: content, commands: commands, layout: { layout })
    controller.schedule = { $0() }
    let page = layout.frames[0]
    store.append(line(store, y: 100), to: page.id)
    XCTAssertTrue(controller.select(tapAt: Vec2(40, 100), reach: 4, on: page))
    XCTAssertGreaterThan(content.accesses, 0, "the handler read the strokes through the context")
    controller.beginDrag()
    controller.updateDrag(.translation(Vec2(30, 30)))
    controller.endDrag(name: "move")
    XCTAssertEqual(commands.undoCount, 1)
    XCTAssertEqual(store.strokes(on: page.id)?.strokes.first?.nodes.first?.x ?? 0, 50, accuracy: 1e-4)
    XCTAssertTrue(controller.delete())
    XCTAssertEqual(store.strokeCount(on: page.id), 0)
    commands.undo()
    commands.undo()
    XCTAssertEqual(store.strokes(on: page.id)?.strokes.first?.nodes.first?.x ?? 0, 20, accuracy: 1e-4)
  }

  func testTheConvenienceInitialisersWrapTheStoreInTheNotebooksContent() {
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let stack = CommandStack(content: NotebookContent(strokes: store))
    XCTAssertTrue(commands.canUndo == stack.canUndo)
    XCTAssertTrue(CommandContext(store: store).content.strokes === store)
    XCTAssertTrue(CommandContext(content: NotebookContent(strokes: store)).store === store)
  }

  func testAClipItemPastesThroughTheContext() throws {
    let store = StrokeStore()
    let content = CountingContent(store)
    let page = PageID()
    let clip = StrokeClip(strokes: [line(store, y: 10), line(store, y: 20)])
    let made = try XCTUnwrap(clip.pasted(onto: page, offset: Vec2(5, 5), content: content))
    XCTAssertEqual((made.result as? StrokeSet)?.count, 2)
    XCTAssertEqual(store.strokeCount(on: page), 0, "a paste is a command, not yet applied")
    XCTAssertGreaterThan(content.accesses, 0)
    made.command.apply(in: CommandContext(content: content))
    XCTAssertEqual(store.strokeCount(on: page), 2)
  }
}
