import XCTest
import InkCore
@testable import InkAsk

/// Real answers of the drawing prompt (`scripts/replays`, what the fake orca plays back): each one is drawn on a card, at pen speed, to the last stroke.
final class RealAnswerTests: XCTestCase {
  private func answer(_ name: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try String(contentsOf: root.appendingPathComponent("scripts/replays/\(name).jsonl"), encoding: .utf8)
  }

  func testEveryRealAnswerIsDrawnInsideTheCardAndPlaysToTheEnd() throws {
    for (name, fps) in [("dfs", 60.0), ("dfs-more", 60), ("circuit", 60), ("crowded", 60), ("dfs", 5), ("crowded", 3)] {
      let draft = DraftDrawing(notebook: notebook)
      let clock = ManualClock()
      let playback = DraftPlayback(draft: draft, clock: clock)
      var revealed = 0
      let counter = CountingObserver { revealed += $0 }
      playback.observers.add(counter)
      AskAnswerReplay.apply(try answer(name), to: draft)
      let strokes = draft.ops.reduce(0) { $0 + $1.strokes.count }
      XCTAssertGreaterThan(strokes, 20, name)
      var frames = 0
      while playback.isBusy, frames < Int(fps * 30) {
        clock.now += 1.0 / fps
        playback.tick()
        frames += 1
      }
      XCTAssertFalse(playback.isBusy, "\(name) at \(fps) fps: still drawing after 30 s (\(playback.pendingStrokeCount) strokes left)")
      XCTAssertEqual(revealed, strokes, name)
      XCTAssertLessThan(Double(frames) / fps, 6, "\(name): drawn within about 2 s of arriving, whatever its length")
      XCTAssertLessThanOrEqual(draft.ops.flatMap(\.strokes).compactMap { $0.bounds?.maxX }.max() ?? 0, 360, name)
    }
  }
}

private final class CountingObserver: DraftPlaybackObserver {
  let onReveal: (Int) -> Void
  init(_ onReveal: @escaping (Int) -> Void) { self.onReveal = onReveal }
  func playback(_ playback: DraftPlayback, didReveal strokes: [PlayedStroke]) { onReveal(strokes.count) }
  func playback(_ playback: DraftPlayback, didGrow stroke: PlayedStroke?) {}
  func playback(_ playback: DraftPlayback, didRemove ids: [StrokeID]) {}
}
