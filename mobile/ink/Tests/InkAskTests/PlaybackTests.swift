import XCTest
import InkCore
@testable import InkAsk

private final class PlaybackRecorder: DraftPlaybackObserver {
  var revealed: [PlayedStroke] = []
  var revealBatches = 0
  var grows: [PlayedStroke?] = []
  var removed: [StrokeID] = []
  var busy: [Bool] = []
  var revealTimes: [StrokeID: TimeInterval] = [:]
  var now: () -> TimeInterval = { 0 }
  func playback(_ playback: DraftPlayback, didReveal strokes: [PlayedStroke]) {
    revealed += strokes
    for s in strokes { revealTimes[s.stroke.id] = now() }
    revealBatches += 1
  }
  func playback(_ playback: DraftPlayback, didGrow stroke: PlayedStroke?) { grows.append(stroke) }
  func playback(_ playback: DraftPlayback, didRemove ids: [StrokeID]) { removed += ids }
  func playback(_ playback: DraftPlayback, didChangeBusy isBusy: Bool) { busy.append(isBusy) }
}

final class PlaybackTests: XCTestCase {
  private let clock = ManualClock()
  private let draft = DraftDrawing(notebook: notebook)
  private let recorder = PlaybackRecorder()

  private func playback(_ configuration: PlaybackConfiguration = PlaybackConfiguration()) -> DraftPlayback {
    let p = DraftPlayback(draft: draft, clock: clock, configuration: configuration)
    p.observers.add(recorder)
    recorder.now = { [clock] in clock.now }
    return p
  }

  /// A line of `length` units: a second of pen at the natural speed is 420.
  private func line(_ id: String, length: Double = 420, y: Double = 10) {
    XCTAssertTrue(draft.applyDraw(id: id, op: decodeOp(#"{"k":"line","from":[10,\#(y)],"to":[\#(10 + length),\#(y)]}"#)).ok)
  }

  private func run(_ p: DraftPlayback, seconds: Double, step: Double = 1.0 / 60) {
    var t = 0.0
    while t < seconds {
      clock.now += step
      p.tick()
      t += step
    }
  }

  private func drawnLength(_ s: Stroke) -> Double { StrokeProfile(s).total }

  // MARK: Pen speed

  func testABurstIsDrawnStrokeByStrokeAtPenSpeed() {
    var config = PlaybackConfiguration()
    config.maximumLag = 1000
    let p = playback(config)
    line("a", y: 10); line("b", y: 40); line("c", y: 70)
    XCTAssertTrue(p.isBusy)
    XCTAssertEqual(p.pendingStrokeCount, 3)
    XCTAssertEqual(recorder.busy, [true])
    XCTAssertTrue(recorder.revealed.isEmpty, "nothing shows before the pen moves")

    run(p, seconds: 0.5)
    let growing = try! XCTUnwrap(p.growing)
    XCTAssertEqual(drawnLength(growing.stroke), 210, accuracy: 12, "half a second at 420 a second")
    XCTAssertEqual(growing.stroke.id, draft.ops[0].strokes[0].id, "the first op, as it came")
    XCTAssertEqual(growing.stroke.nodes.count % 2, 1)
    XCTAssertTrue(recorder.revealed.isEmpty)

    run(p, seconds: 0.6)
    XCTAssertEqual(recorder.revealed.map(\.stroke.id), [draft.ops[0].strokes[0].id], "one stroke done, the second under way")
    XCTAssertEqual(p.growing?.stroke.id, draft.ops[1].strokes[0].id)
    run(p, seconds: 2.0)
    XCTAssertEqual(recorder.revealed.map(\.stroke), draft.ops.flatMap(\.strokes), "in the order they came, whole")
    XCTAssertNil(p.growing)
    XCTAssertFalse(p.isBusy)
    XCTAssertEqual(recorder.busy, [true, false])
    XCTAssertNil(recorder.grows.last ?? nil)
    let lengths = recorder.grows.compactMap { $0 }.filter { $0.stroke.id == draft.ops[0].strokes[0].id }.map { drawnLength($0.stroke) }
    XCTAssertEqual(lengths, lengths.sorted(), "a stroke only grows")
  }

  func testThePenSpeedsUpSoItIsNeverMoreThanTheLagBehindTheStream() {
    let p = playback()
    var arrival: [StrokeID: TimeInterval] = [:]
    var burst = 0
    func arrive(lines count: Int, length: Double) {
      for i in 0..<count {
        line("b\(burst)-\(i)", length: length, y: 10 + Double(i % 60) * 12)
        arrival[draft.ops.last!.strokes[0].id] = clock.now
      }
      burst += 1
    }
    arrive(lines: 100, length: 400)
    for _ in 0..<600 {
      clock.now += 1.0 / 60
      p.tick()
    }
    XCTAssertFalse(p.isBusy, "100 seconds of pen time arrived at once and was drawn within ten")
    let firstBurst = draft.ops.prefix(100).map { recorder.revealTimes[$0.strokes[0].id]! - arrival[$0.strokes[0].id]! }
    XCTAssertLessThanOrEqual(firstBurst.max()!, 2.0 + 0.1)
    XCTAssertEqual(recorder.revealed.count, 100)

    for _ in 0..<20 {
      arrive(lines: 5, length: 400)
      for _ in 0..<30 {
        clock.now += 1.0 / 60
        p.tick()
      }
    }
    for _ in 0..<600 {
      clock.now += 1.0 / 60
      p.tick()
    }
    XCTAssertFalse(p.isBusy)
    let lags = draft.ops.map { recorder.revealTimes[$0.strokes[0].id]! - arrival[$0.strokes[0].id]! }
    XCTAssertLessThanOrEqual(lags.max()!, 2.0 + 0.1, "a stream five times faster than the pen is still never behind by more than the lag")
    XCTAssertEqual(recorder.revealed.map(\.stroke.id), draft.ops.flatMap(\.strokes).map(\.id), "in order")
  }

  func testAQuietStreamIsDrawnAtTheNaturalSpeed() {
    let p = playback()
    var started: TimeInterval
    var lags: [Double] = []
    for i in 0..<4 {
      started = clock.now
      line("q\(i)", y: 20 + Double(i) * 30)
      let before = recorder.revealed.count
      while recorder.revealed.count == before {
        clock.now += 1.0 / 60
        p.tick()
      }
      lags.append(clock.now - started)
      run(p, seconds: 2)
    }
    for lag in lags { XCTAssertEqual(lag, 420.0 / 420 + 0.0, accuracy: 0.1, "a 420 unit line takes a second when nothing else waits") }
  }

  func testAStrokeAfterAPauseStartsAtItsStartAtTheNaturalSpeed() {
    let p = playback()
    for i in 0..<30 { line("burst\(i)", y: 10 + Double(i) * 20) }
    p.finishNow()
    clock.now += 20
    line("later", y: 700)
    clock.now += 1.0 / 60
    p.tick()
    XCTAssertEqual(drawnLength(p.growing!.stroke), 7, accuracy: 0.5, "one frame of pen: not the time nothing was drawn, nor the work finishNow skipped")
  }

  func testAFrameIsCheapWithTheLargestAnswerWaiting() {
    let p = playback()
    let text = decodeOp(#"{"k":"text","x":10,"y":10,"size":8,"text":"\#(String(repeating: "writing ", count: 120))"}"#)
    for i in 0..<20 { XCTAssertTrue(draft.applyDraw(id: "t\(i)", op: text).ok) }
    XCTAssertGreaterThan(p.pendingStrokeCount, 15_000)
    clock.now += 0.0001
    p.tick()
    let start = Date()
    for _ in 0..<100 { clock.now += 1e-6; p.tick() }
    let each = Date().timeIntervalSince(start) / 100
    XCTAssertLessThan(each, 0.0005)
  }

  // MARK: Ending early, undo, keep

  func testFinishNowShowsTheRest() {
    let p = playback()
    line("a"); line("b"); line("c")
    run(p, seconds: 0.5)
    p.finishNow()
    XCTAssertEqual(recorder.revealed.map(\.stroke), draft.ops.flatMap(\.strokes))
    XCTAssertNil(p.growing)
    XCTAssertNil(recorder.grows.last ?? nil)
    XCTAssertFalse(p.isBusy)
    XCTAssertEqual(recorder.busy, [true, false])
    run(p, seconds: 1)
    XCTAssertEqual(recorder.revealed.count, 3)
  }

  func testUndoWorksOnQueuedHalfDrawnAndFinishedOps() {
    var config = PlaybackConfiguration()
    config.maximumLag = 1000
    let p = playback(config)
    for (i, id) in ["a", "b", "c", "d"].enumerated() { line(id, y: 10 + Double(i) * 30) }
    run(p, seconds: 1.2)
    XCTAssertEqual(recorder.revealed.count, 1)
    XCTAssertEqual(p.growing?.stroke.id, draft.ops[1].strokes[0].id)
    let gone = [draft.ops[0], draft.ops[1]].flatMap(\.strokes).map(\.id)
    XCTAssertTrue(draft.applyDraw(id: "u", op: decodeOp(#"{"k":"undo","ids":["a","b","d"]}"#)).ok)
    XCTAssertEqual(Set(recorder.removed), Set(gone), "the finished one and the half drawn one go; the queued one was never shown")
    XCTAssertNil(p.growing)
    XCTAssertEqual(p.pendingStrokeCount, 1)
    XCTAssertEqual(p.revealedStrokes(on: notebook.pages[1].id), [])
    run(p, seconds: 3)
    XCTAssertEqual(recorder.revealed.map(\.stroke.id).suffix(1), [draft.ops[0].strokes[0].id], "only c is left, and it is drawn")
    XCTAssertEqual(draft.ops.map(\.id), ["c"])
    XCTAssertEqual(p.revealedStrokes(on: notebook.pages[1].id), draft.ops[0].strokes)
    XCTAssertFalse(p.isBusy)
  }

  func testKeepAndClearWhilePlaying() {
    for keep in [true, false] {
      let fresh = DraftDrawing(notebook: notebook)
      let recording = PlaybackRecorder()
      let p = DraftPlayback(draft: fresh, clock: clock)
      p.observers.add(recording)
      for i in 0..<4 { XCTAssertTrue(fresh.applyDraw(id: "o\(i)", op: decodeOp(#"{"k":"line","from":[10,\#(10 + i * 20)],"to":[400,\#(30 + i * 20)]}"#)).ok) }
      for _ in 0..<70 { clock.now += 1.0 / 60; p.tick() }
      let shown = recording.revealed.map(\.stroke.id) + (p.growing.map { [$0.stroke.id] } ?? [])
      XCTAssertFalse(shown.isEmpty)
      XCTAssertLessThan(recording.revealed.count, 4, "still playing")
      let store = StrokeStore()
      if keep {
        let command = fresh.keep(into: store, existing: Set(notebook.pages.map(\.id)))
        XCTAssertEqual((command as? AskDrawingCommand)?.pages.flatMap(\.strokes).count, 4, "keep has everything received, played or not")
      } else {
        fresh.clear()
      }
      XCTAssertEqual(Set(recording.removed), Set(shown), "the view loses what it showed")
      XCTAssertFalse(p.isBusy)
      XCTAssertNil(p.growing)
      let before = recording.revealed.count
      for _ in 0..<120 { clock.now += 1.0 / 60; p.tick() }
      XCTAssertEqual(recording.revealed.count, before, "nothing is drawn after")
    }
  }

  // MARK: Growing a stroke

  func testAStrokeCutAtALengthIsItsFirstPart() {
    let interpreter = OpInterpreter(style: InkStyle(penWidth: 3))
    let ops = [
      #"{"k":"line","from":[10,10],"to":[300,200]}"#, #"{"k":"curve","points":[[10,10],[100,150],[200,20],[300,160]]}"#, #"{"k":"ellipse","x":50,"y":50,"w":200,"h":120}"#,
      #"{"k":"stroke","points":[[10,10,0.1],[50,80,1],[90,20,0.3],[140,90]]}"#, #"{"k":"text","x":10,"y":10,"size":60,"text":"S&g"}"#, #"{"k":"line","from":[10,10],"to":[10,10]}"#,
    ]
    for json in ops {
      guard case .success(let output) = interpreter.interpret(decodeOp(json), pageSize: Vec2(612, 792)) else { return XCTFail(json) }
      for path in output.paths {
        let full = Stroke(id: StrokeID(1), color: output.color, nodes: StrokeNodeBuilder.nodes(for: path))
        let profile = StrokeProfile(full)
        for fraction in stride(from: 0.0, through: 1.0, by: 0.125) {
          let cut = profile.prefix(length: profile.total * fraction)
          XCTAssertEqual(cut.id, full.id)
          XCTAssertEqual(cut.nodes.count % 2, 1, json)
          XCTAssertEqual(cut.nodes[0], full.nodes[0])
          XCTAssertTrue(cut.nodes.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.r > 0 }, json)
          if !full.isDot { XCTAssertEqual(StrokeProfile(cut).total, profile.total * fraction, accuracy: 0.02 * profile.total + 0.05, "\(json) at \(fraction)") }
          XCTAssertLessThanOrEqual(cut.nodes.count, full.nodes.count + 2)
        }
        XCTAssertEqual(profile.prefix(length: profile.total), full)
        XCTAssertEqual(profile.prefix(length: .infinity), full)
      }
    }
  }
}
