import XCTest
import InkCore
@testable import InkLibrary

/// Time for the picture tests: a sleep moves it (so a retry's wait passes at once) and lets go of the thread for a moment, so nothing really waits.
final class PictureClock {
  var time = Date(timeIntervalSince1970: 1_800_000_000)
  var now: () -> Date { { [self] in time } }
  func advance(_ seconds: TimeInterval) { time = time.addingTimeInterval(seconds) }
  var sleeper: (TimeInterval) async -> Void { { [self] seconds in advance(seconds); try? await Task.sleep(nanoseconds: 200_000) } }
}

/// Draws a page as `PNG:` + the SHA-256 of the page file AS IT IS when the drawing starts, so a test reads off any picture which file it came from.
final class FakeRenderer: PageRendering {
  var rendered: [String] = []
  /// Runs while a page is "being drawn" (the owner saves, a page goes).
  var whileDrawing: ((URL, String) -> Void)?
  var fail = false

  func renderPicture(notebook package: URL, page: PageID) async -> Data? {
    let id = page.raw.uuidString.lowercased()
    guard !fail, let file = PackageFiles.scan(package).first(where: { $0.name == "pages/" + id }), let bytes = try? Data(contentsOf: file.url) else { return nil }
    rendered.append(id)
    whileDrawing?(file.url, id)
    return Data("PNG:".utf8) + Data(Digest.hex(bytes).utf8)
  }
}

final class FakeConditions: PictureConditions {
  var allowed = Set(PicturePriority.allCases)
  var checks = 0
  /// The ask's own request goes whatever the owner is doing (as the app's conditions do).
  func allows(_ priority: PicturePriority) -> Bool { checks += 1; return priority == .requested || allowed.contains(priority) }
}

/// A notebook of `pages` pages with a stroke on each (so each has a page file), saved and ready to push.
@discardableResult
func makeInkNotebook(on device: Device, title: String = "Pictures", pages count: Int = 2, edited: Date? = nil) throws -> NotebookRecord {
  let record = try device.library.create(title: title, template: .gridDark)
  let package = device.library.packageURL(record.id)
  let pages = (0..<count).map { _ in Page(background: .template(.gridDark)) }
  let opened = try NotebookStorage.open(at: package, makePages: { [] })
  let store = StrokeStore()
  var strokes: [PageID: [Stroke]] = [:]
  for (index, page) in pages.enumerated() {
    strokes[page.id] = [Stroke(id: store.makeStrokeID(), color: InkColor(hex: UInt32(0x102030 + index)), nodes: StrokeChain.line(from: StrokeNode(Vec2(10, 20), radius: 1), to: StrokeNode(Vec2(80, 60 + Double(index)), radius: 2)))]
  }
  try opened.storage.write(pages: pages, strokes: strokes)
  device.clock.tick()
  device.library.noteSaved(record.id, summary: NotebookSummary(pages: pages))
  if let edited { device.library.update(record.id) { $0.editedAt = edited } }
  return record
}

/// Adds one more stroke to the page at `index` (the owner writes more on it).
func writeMore(on device: Device, _ id: UUID, page index: Int = 0, seed: Int = 7) throws {
  try writeStroke(into: device.library.packageURL(id), page: index, seed: seed)
  device.clock.tick()
  let pages = try NotebookStorage.readAll(at: device.library.packageURL(id)).pages
  device.library.noteSaved(id, summary: NotebookSummary(pages: pages))
}

extension FakeInkServer {
  /// The hash of each page the server's row lists, by page id.
  func listedPages(_ id: UUID) -> [String: String] {
    Dictionary(uniqueKeysWithValues: (rows[id.uuidString.lowercased()]?.notebook.pages ?? []).map { ($0.id.lowercased(), $0.hash.lowercased()) })
  }

  /// The pictures the server holds: "page/hash".
  func heldPictures(_ id: UUID) -> Set<String> { Set((previews[id.uuidString.lowercased()] ?? [:]).keys) }
}

final class PictureRig {
  let device: Device
  let server: FakeInkServer
  let renderer: FakeRenderer
  let conditions: FakeConditions
  let clock: PictureClock
  let state: MemoryPictureState
  let service: PictureSyncService

  init(device: Device, server: FakeInkServer, state: MemoryPictureState = MemoryPictureState(), runner: SyncRunning? = nil) {
    let clock = PictureClock(), renderer = FakeRenderer(), conditions = FakeConditions()
    self.device = device
    self.server = server
    self.clock = clock
    self.renderer = renderer
    self.conditions = conditions
    self.state = state
    service = PictureSyncService(
      library: device.library, server: InkApi(settings: device.settings, transport: server), renderer: renderer, conditions: conditions, state: state, syncRunner: runner,
      now: clock.now, pacing: .standard, sleeper: clock.sleeper)
  }

  /// A sync, then what the app does after it: tell the pictures, and wait for them.
  @discardableResult
  func syncThenPictures() async throws -> SyncReport {
    let report = try await device.sync()
    service.syncDidFinish(report)
    await service.idle()
    return report
  }
}
