import Foundation
import InkCore

/// Time for the playback: the system's in the app, a hand-turned one in a test.
public protocol PlaybackClock: AnyObject {
  var now: TimeInterval { get }
}

public final class SystemPlaybackClock: PlaybackClock {
  public init() {}
  public var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

public struct PlaybackConfiguration: Equatable {
  /// How fast the pen moves, page units per second: brisk, about a line of handwriting in a second.
  public var penSpeed = 420.0
  /// The pause between two strokes (the pen lifts), seconds.
  public var liftPause = 0.05
  /// The least time a stroke takes (a dot, a tiny tick of a letter).
  public var minimumStrokeTime = 0.04
  /// A stroke is finished at most this long after it arrived: when the pen would be later than that at its natural speed it moves faster, so it is
  /// never more than about this far behind the stream, however much comes at once.
  public var maximumLag = 2.0
  /// The pen never moves more than this many times faster than its natural speed.
  public var maximumSpeedUp = 1000.0
  /// A `tick` after a longer stall (the app was in the background) counts as this long.
  public var maximumFrameStep = 0.5

  public init() {}
}

/// A stroke on a page, as the view needs it.
public struct PlayedStroke: Equatable {
  public let page: PageID
  public let stroke: Stroke
}

/// What the view that shows the draft over the page is told. It keeps the finished strokes as ink of its own and draws the growing one as a live
/// stroke, so a frame of playback changes one stroke, never the page's ink.
public protocol DraftPlaybackObserver: AnyObject {
  /// Strokes that are finished, in order: add them to the page's draft ink. A stroke that was growing arrives here under the same id.
  func playback(_ playback: DraftPlayback, didReveal strokes: [PlayedStroke])
  /// The stroke being drawn, cut where the pen is now (same id as the finished stroke will have); nil when no stroke is being drawn.
  func playback(_ playback: DraftPlayback, didGrow stroke: PlayedStroke?)
  /// Strokes the view has (finished or growing) that are gone: an undo op, `keep` (they are the notebook's now) or `clear`.
  func playback(_ playback: DraftPlayback, didRemove ids: [StrokeID])
  /// Something is left to draw (start calling `tick` every frame) or nothing is (stop).
  func playback(_ playback: DraftPlayback, didChangeBusy isBusy: Bool)
}

public extension DraftPlaybackObserver {
  func playback(_ playback: DraftPlayback, didChangeBusy isBusy: Bool) {}
}

/// Draws what the draft has accepted at pen speed, stroke by stroke, a stroke growing along its path, so an answer that arrived in one burst
/// still looks written live. The draft (the model) already has every op the moment it is accepted: this is only what is shown so far.
///
/// - `tick()` moves the pen by the time since the last tick (call it every frame while `isBusy`); `clock` is injected.
/// - The pen speeds up when what is left would take longer than `maximumLag`, so it is never far behind the stream.
/// - `finishNow()` shows the rest at once.
/// - An op undone (queued, half drawn or finished) goes at once; `keep`/`clear` on the draft empty the playback too, and `keep` has the whole
///   drawing, played or not.
public final class DraftPlayback: DraftDrawingObserver {
  private struct Item {
    let opID: String
    let page: PageID
    let profile: StrokeProfile
    let duration: Double
    let deadline: TimeInterval
    var finishesAt = 0.0
  }

  public let observers = ObserverList<DraftPlaybackObserver>()
  public let configuration: PlaybackConfiguration
  private let clock: PlaybackClock
  private weak var draft: DraftDrawing?

  private var queue: [Item] = []
  private var head = 0
  private var current: Item?
  private var elapsed = 0.0
  private var pause = 0.0
  /// Natural pen time (strokes and lifts) handed out so far and used so far, since the queue was last empty: an item is due when
  /// `workDone` reaches its `finishesAt`.
  private var workQueued = 0.0
  private var workDone = 0.0
  private var lastTick: TimeInterval
  private var revealed: [PageID: [Stroke]] = [:]
  private var revealedByOp: [String: [StrokeID]] = [:]
  private var strokeOwner: [StrokeID: String] = [:]
  private var wasBusy = false

  public init(draft: DraftDrawing, clock: PlaybackClock = SystemPlaybackClock(), configuration: PlaybackConfiguration = PlaybackConfiguration()) {
    self.draft = draft
    self.clock = clock
    self.configuration = configuration
    lastTick = clock.now
    for op in draft.ops { enqueue(op) }
    draft.observers.add(self)
    updateBusy()
  }

  public var isBusy: Bool { current != nil || head < queue.count || pause > 0 }
  public var pendingStrokeCount: Int { queue.count - head + (current == nil ? 0 : 1) }
  /// The stroke being drawn, as far as the pen has got.
  public var growing: PlayedStroke? {
    guard let current else { return nil }
    return PlayedStroke(page: current.page, stroke: current.profile.prefix(length: current.profile.total * progress(of: current)))
  }

  /// The finished strokes on a page (what a view that appears late starts from).
  public func revealedStrokes(on page: PageID) -> [Stroke] { revealed[page] ?? [] }

  // MARK: Time

  public func tick() {
    let now = clock.now
    let step = min(max(now - lastTick, 0), configuration.maximumFrameStep)
    lastTick = now
    guard isBusy else { return }
    var budget = step * speedUp(at: now)
    var finished: [PlayedStroke] = []
    while true {
      if pause > 0 {
        let used = min(pause, budget)
        pause -= used
        budget -= used
        workDone += used
        if pause > 0 { break }
      }
      if current == nil {
        guard let next = dequeue() else { break }
        current = next
        elapsed = 0
      }
      guard let item = current else { break }
      let left = item.duration - elapsed
      if budget < left {
        elapsed += budget
        workDone += budget
        break
      }
      budget -= left
      workDone += left
      finished.append(PlayedStroke(page: item.page, stroke: item.profile.stroke))
      current = nil
      elapsed = 0
      pause = head < queue.count ? configuration.liftPause : 0
    }
    publish(finished)
  }

  /// Shows everything that is left.
  public func finishNow() {
    var finished: [PlayedStroke] = []
    if let item = current { finished.append(PlayedStroke(page: item.page, stroke: item.profile.stroke)) }
    current = nil
    elapsed = 0
    pause = 0
    while let item = dequeue() { finished.append(PlayedStroke(page: item.page, stroke: item.profile.stroke)) }
    publish(finished)
  }

  /// How many times faster than natural the pen must move now for every stroke to be done within `maximumLag` of its arrival.
  private func speedUp(at now: TimeInterval) -> Double {
    var needed = 1.0
    func consider(_ item: Item) {
      needed = max(needed, (item.finishesAt - workDone) / max(item.deadline - now, 0.05))
    }
    if let current { consider(current) }
    for i in head..<queue.count { consider(queue[i]) }
    return min(needed, configuration.maximumSpeedUp)
  }

  private func progress(of item: Item) -> Double { item.duration > 0 ? min(max(elapsed / item.duration, 0), 1) : 1 }

  private func publish(_ finished: [PlayedStroke]) {
    for play in finished {
      revealed[play.page, default: []].append(play.stroke)
    }
    for (opID, ids) in revealedIDs(of: finished) { revealedByOp[opID, default: []] += ids }
    if !finished.isEmpty { observers.notify { $0.playback(self, didReveal: finished) } }
    observers.notify { $0.playback(self, didGrow: self.growing) }
    updateBusy()
  }

  private func revealedIDs(of finished: [PlayedStroke]) -> [String: [StrokeID]] {
    var out: [String: [StrokeID]] = [:]
    for play in finished {
      if let op = strokeOwner[play.stroke.id] { out[op, default: []].append(play.stroke.id) }
    }
    return out
  }

  private func updateBusy() {
    let busy = isBusy
    guard busy != wasBusy else { return }
    wasBusy = busy
    observers.notify { $0.playback(self, didChangeBusy: busy) }
  }

  // MARK: The queue

  private func enqueue(_ op: DraftOp) {
    for stroke in op.strokes {
      let profile = StrokeProfile(stroke)
      let duration = max(profile.total / configuration.penSpeed, configuration.minimumStrokeTime)
      workQueued += duration + configuration.liftPause
      queue.append(Item(opID: op.id, page: op.page, profile: profile, duration: duration, deadline: clock.now + configuration.maximumLag, finishesAt: workQueued))
      strokeOwner[stroke.id] = op.id
    }
  }

  private func dequeue() -> Item? {
    guard head < queue.count else { return nil }
    let item = queue[head]
    head += 1
    if head > 256, head * 2 > queue.count {
      queue.removeFirst(head)
      head = 0
    }
    return item
  }

  // MARK: The draft

  public func draft(_ draft: DraftDrawing, didAdd op: DraftOp) {
    enqueue(op)
    updateBusy()
  }

  public func draft(_ draft: DraftDrawing, didRemove ops: [DraftOp]) {
    let gone = Set(ops.map(\.id))
    var removedIDs: [StrokeID] = []
    queue = Array(queue[head...].filter { !gone.contains($0.opID) })
    head = 0
    var growingRemoved = false
    if let item = current, gone.contains(item.opID) {
      removedIDs.append(item.profile.stroke.id)
      current = nil
      elapsed = 0
      pause = 0
      growingRemoved = true
    }
    workQueued = 0
    workDone = 0
    if var item = current {
      workQueued = item.duration + configuration.liftPause
      workDone = elapsed
      item.finishesAt = workQueued
      current = item
    }
    for i in queue.indices {
      workQueued += queue[i].duration + configuration.liftPause
      queue[i].finishesAt = workQueued
    }
    for id in gone {
      guard let ids = revealedByOp.removeValue(forKey: id) else { continue }
      removedIDs += ids
    }
    if !removedIDs.isEmpty {
      let set = Set(removedIDs)
      for (page, strokes) in revealed { revealed[page] = strokes.filter { !set.contains($0.id) } }
    }
    for op in ops { for stroke in op.strokes { strokeOwner[stroke.id] = nil } }
    if !removedIDs.isEmpty { observers.notify { $0.playback(self, didRemove: removedIDs) } }
    if growingRemoved { observers.notify { $0.playback(self, didGrow: nil) } }
    updateBusy()
  }
}
