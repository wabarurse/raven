import PencilKit
import XCTest
@testable import ravenh

/// Pen presets (canvas feedback round 2): the shipped defaults, JSON
/// persistence across "launches" (a fresh store on the same defaults), add /
/// remove / dedupe, and the colour-wheel conversions.
@MainActor
final class ToolPresetTests: XCTestCase {
  private var suiteName: String!
  private var defaults: UserDefaults!

  override func setUp() {
    super.setUp()
    suiteName = "ravenh.tests.presets.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    super.tearDown()
  }

  func testAFreshStoreStartsWithWhiteOrangeBluePink() {
    let store = ToolPresetStore(defaults: defaults)
    XCTAssertEqual(store.presets.map(\.displayName), ["white", "orange", "blue", "pink"])
    XCTAssertEqual(store.presets.first?.colorHex, "#F3F3F3", "white first: it reads on the dark page")
    XCTAssertTrue(store.presets.allSatisfy { $0.nib == .fountain && $0.width == ToolPresetFactory.defaultWidth })
  }

  func testPresetsPersistAcrossLaunches() throws {
    let store = ToolPresetStore(defaults: defaults)
    let highlighter = ToolPreset(nib: .highlighter, colorHex: "#ffe066", width: 12)
    XCTAssertEqual(store.add(highlighter), highlighter)
    let blue = try XCTUnwrap(store.presets.first { $0.displayName == "blue" })
    store.remove(id: blue.id)

    let relaunched = ToolPresetStore(defaults: defaults)
    XCTAssertEqual(relaunched.presets, store.presets)
    XCTAssertEqual(relaunched.presets.map(\.displayName), ["white", "orange", "pink", "#ffe066 highlighter 12pt"])
    XCTAssertEqual(relaunched.presets.last?.nib, .highlighter)
    XCTAssertEqual(relaunched.presets.last?.colorHex, "#FFE066", "hex is normalised")
    // Stored as JSON under the versioned key.
    let data = try XCTUnwrap(defaults.data(forKey: ToolPresetStore.defaultsKey))
    XCTAssertEqual(try JSONDecoder().decode([ToolPreset].self, from: data), store.presets)
  }

  func testRemovingEveryPresetPersistsAnEmptyRowNotTheDefaults() {
    let store = ToolPresetStore(defaults: defaults)
    for preset in store.presets { store.remove(id: preset.id) }
    XCTAssertTrue(ToolPresetStore(defaults: defaults).presets.isEmpty)
    store.resetToDefaults()
    XCTAssertEqual(ToolPresetStore(defaults: defaults).presets.count, 4)
  }

  func testCorruptStorageFallsBackToTheDefaults() {
    defaults.set(Data("not json".utf8), forKey: ToolPresetStore.defaultsKey)
    XCTAssertEqual(ToolPresetStore(defaults: defaults).presets.count, 4)
  }

  func testAddingAPenAlreadySavedReturnsTheExistingPresetAndTheRowHasALimit() {
    let store = ToolPresetStore(defaults: defaults)
    let white = store.presets[0]
    let again = ToolPresetFactory.preset(from: Pen(nib: .fountain, colorHex: "#f3f3f3", width: 5))
    XCTAssertEqual(store.add(again)?.id, white.id)
    XCTAssertEqual(store.presets.count, 4)
    for i in 0..<20 { store.add(ToolPreset(nib: .monoline, colorHex: "#000000", width: Double(i + 1))) }
    XCTAssertEqual(store.presets.count, ToolPresetStore.limit)
    XCTAssertTrue(store.isFull)
    XCTAssertNil(store.add(ToolPreset(nib: .calligraphy, colorHex: "#123456", width: 3)))
  }

  func testFactoryMakesAPresetFromThePenInHandAndItsToolFromThePreset() {
    let preset = ToolPresetFactory.preset(from: Pen(nib: .calligraphy, colorHex: "#65B4F1", width: 99))
    XCTAssertEqual(preset.width, ToolPresetFactory.widthRange.upperBound, "clamped to the slider")
    XCTAssertTrue(preset.matches(preset.pen))
    XCTAssertFalse(preset.matches(Pen(nib: .fountain, colorHex: "#65B4F1", width: 20)))
    let tool = PenFactory.tool(for: preset.pen, displayScale: 1)
    XCTAssertEqual(tool.inkType, .fountainPen)
    XCTAssertEqual(PenFactory.tool(for: Pen(nib: .highlighter, colorHex: "#FFE066", width: 4), displayScale: 1).inkType, .marker)
  }

  func testColourWheelRoundTripsHex() {
    for hex in ["#F7B382", "#65B4F1", "#FC7E9C", "#15803D", "#000000", "#FFFFFF"] {
      XCTAssertEqual(HSB(hex: hex).hex, hex)
    }
    XCTAssertEqual(HSB(hue: 0, saturation: 1, brightness: 1).hex, "#FF0000")
    XCTAssertEqual(HSB(hue: 1.0 / 3, saturation: 1, brightness: 1).hex, "#00FF00")
    XCTAssertEqual(HSB(hue: 0.5, saturation: 0, brightness: 1).hex, "#FFFFFF", "the wheel's centre is white")
  }

  func testNotebookModelAppliesAndSavesPresets() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-presets-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    // The pen in hand lives in the standard defaults; put the user's back after.
    let penKeys = ["ravenh.color", "ravenh.strokeWidth", "ravenh.nib"]
    let saved = penKeys.map { UserDefaults.standard.object(forKey: $0) }
    addTeardownBlock { for (key, value) in zip(penKeys, saved) { UserDefaults.standard.set(value, forKey: key) } }
    let app = try AppModel(root: root, session: MockServer.session)
    let hnote = try app.repo.createHnote(title: "presets")
    let model = NotebookModel(hnoteId: hnote.id, app: app, presets: ToolPresetStore(defaults: defaults))
    model.tool = .eraser
    let pink = try XCTUnwrap(model.presets.presets.first { $0.displayName == "pink" })
    model.apply(pink)
    XCTAssertEqual(model.tool, .pen)
    XCTAssertEqual(model.color, pink.colorHex)
    XCTAssertEqual(model.selectedPreset?.id, pink.id)

    model.nib = .highlighter
    model.strokeWidth = 14
    XCTAssertNil(model.selectedPreset)
    let added = try XCTUnwrap(model.saveCurrentAsPreset())
    XCTAssertEqual(model.selectedPreset?.id, added.id)
    XCTAssertEqual(ToolPresetStore(defaults: defaults).presets.last, added)
    model.removePreset(added)
    XCTAssertNil(model.selectedPreset)
    model.leave()
  }
}
