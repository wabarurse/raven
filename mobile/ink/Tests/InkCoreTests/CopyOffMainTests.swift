import XCTest
@testable import InkCore

/// A copy encodes its archive off the main thread when it is given a queue: the call returns before the clipboard is written, a paste
/// in between uses the copy from memory, a newer copy wins, and the result on the clipboard is the same bytes as the synchronous copy.
final class CopyOffMainTests: XCTestCase {
  struct Rig {
    let store: StrokeStore
    let controller: SelectionController
    let clipboard: MemoryClipboard
    let layout: NotebookLayout
    let commands: CommandStack
  }

  private func makeRig(queue: DispatchQueue?) -> Rig {
    let layout = NotebookLayout(document: Document(pageCount: 1))
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let clipboard = MemoryClipboard()
    let controller = SelectionController(store: store, commands: commands, layout: { layout }, clipboard: clipboard)
    controller.schedule = { $0() }
    controller.copyQueue = queue
    for k in 0..<40 {
      store.append(Stroke(id: store.makeStrokeID(), color: InkColor(hex: UInt32(0x101010 * (k % 15 + 1))), nodes: StrokeChain.line(from: StrokeNode(Vec2(20 + Double(k), 50), radius: 1), to: StrokeNode(Vec2(60, 90 + Double(k)), radius: 2))), to: layout.frames[0].id)
    }
    return Rig(store: store, controller: controller, clipboard: clipboard, layout: layout, commands: commands)
  }

  private func selectAll(_ rig: Rig) {
    XCTAssertTrue(rig.controller.select(loop: [Vec2(0, 0), Vec2(300, 0), Vec2(300, 300), Vec2(0, 300)], on: rig.layout.frames[0]))
  }

  /// A queue the test releases by hand, so "before" and "after" the encode are observable.
  private func gatedQueue() -> (queue: DispatchQueue, open: () -> Void) {
    let queue = DispatchQueue(label: "test.copy")
    let gate = DispatchSemaphore(value: 0)
    queue.async { gate.wait() }
    return (queue, { gate.signal() })
  }

  func testTheCopyReturnsBeforeTheClipboardIsWrittenAndPasteUsesTheCopyMeanwhile() {
    let gated = gatedQueue()
    let rig = makeRig(queue: gated.queue)
    selectAll(rig)
    XCTAssertTrue(rig.controller.copy())
    XCTAssertNil(rig.clipboard.archive, "the archive is not written yet")
    XCTAssertTrue(rig.controller.hasClip, "but a paste is on offer at once")
    let before = rig.store.strokeCount(on: rig.layout.frames[0].id)
    XCTAssertTrue(rig.controller.paste(at: Vec2(300, 400)), "a paste before the write uses the copy from memory")
    XCTAssertEqual(rig.store.strokeCount(on: rig.layout.frames[0].id), before + 40)

    let written = expectation(description: "archive written")
    gated.open()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { written.fulfill() }
    wait(for: [written], timeout: 5)
    // The write lands on the main queue: let it run.
    let drained = expectation(description: "main drained")
    DispatchQueue.main.async { drained.fulfill() }
    wait(for: [drained], timeout: 5)
    XCTAssertNotNil(rig.clipboard.archive)
  }

  func testTheArchiveIsTheSameBytesAsTheSynchronousCopy() throws {
    let sync = makeRig(queue: nil)
    selectAll(sync)
    sync.controller.copy()
    let queue = DispatchQueue(label: "test.copy2")
    let async = makeRig(queue: queue)
    selectAll(async)
    async.controller.copy()
    queue.sync {}
    let drained = expectation(description: "main drained")
    DispatchQueue.main.async { drained.fulfill() }
    wait(for: [drained], timeout: 5)
    // Ids differ between rigs only if the sets differ: both rigs make the same strokes, and ids are not in the archive.
    XCTAssertEqual(async.clipboard.archive, sync.clipboard.archive)
    XCTAssertFalse(async.controller.hasClip && async.clipboard.archive == nil)
  }

  func testANewerCopyWinsOverAnOlderOneStillBeingEncoded() throws {
    let gated = gatedQueue()
    let rig = makeRig(queue: gated.queue)
    selectAll(rig)
    rig.controller.copy()   // all 40
    XCTAssertTrue(rig.controller.select(tapAt: Vec2(40, 70), reach: 6, on: rig.layout.frames[0]))
    rig.controller.copy()   // one stroke
    gated.open()
    gated.queue.sync {}
    let drained = expectation(description: "main drained")
    DispatchQueue.main.async { drained.fulfill() }
    wait(for: [drained], timeout: 5)
    let data = try XCTUnwrap(rig.clipboard.archive)
    let items = try ClipboardArchive.decode(data, registry: .standard())
    XCTAssertEqual((items.first as? StrokeClip)?.strokes.count, 1, "the second copy is the clipboard's")
  }
}
