import PencilKit
import XCTest
@testable import ravenh

/// Pen presets, GoodNotes-style (canvas feedback round 3): separate colour and
/// width rows (`ColorPresetStore`, `WidthPresetStore` — the highlighter has its
/// own widths), their defaults, JSON persistence across "launches" (a fresh
/// store on the same defaults), the one-time migration of round 2's combined
/// presets, the colour-wheel conversions and the notebook's composed pen.
@MainActor
final class PenPresetStoreTests: XCTestCase {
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

  private func legacy(_ presets: [LegacyToolPreset]) throws {
    defaults.set(try JSONEncoder().encode(presets), forKey: LegacyToolPreset.defaultsKey)
  }

  func testFreshStoresStartWithWhiteOrangeBluePinkAndThreeWidths() {
    let colors = ColorPresetStore(defaults: defaults)
    XCTAssertEqual(colors.colors.map(\.displayName), ["white", "orange", "blue", "pink"])
    XCTAssertEqual(colors.selectedHex, "#F3F3F3", "white first and in hand: it reads on the dark page")
    let pen = WidthPresetStore(kind: .pen, defaults: defaults)
    XCTAssertEqual(pen.widths.map(\.width), [2, 5, 10])
    XCTAssertEqual(pen.selectedWidth, 5, "medium in hand")
    let highlighter = WidthPresetStore(kind: .highlighter, defaults: defaults)
    XCTAssertEqual(highlighter.widths.map(\.width), [3, 5, 8])
    XCTAssertEqual(highlighter.widths.map(\.displayName), ["3 pt", "5 pt", "8 pt"])
  }

  func testColoursPersistAcrossLaunches() throws {
    let store = ColorPresetStore(defaults: defaults)
    let added = try XCTUnwrap(store.add(hex: "#ff0000"))
    XCTAssertEqual(store.selected, added, "a new colour is in hand")
    XCTAssertEqual(store.add(hex: "#FF0000"), added, "an existing colour is selected, not duplicated")
    store.update(id: added.id, hex: "#00ff00")
    let blue = try XCTUnwrap(store.colors.first { $0.displayName == "blue" })
    store.remove(id: blue.id)

    let relaunched = ColorPresetStore(defaults: defaults)
    XCTAssertEqual(relaunched.colors, store.colors)
    XCTAssertEqual(relaunched.colors.map(\.displayName), ["white", "orange", "pink", "#00ff00"])
    XCTAssertEqual(relaunched.selectedHex, "#00FF00", "the selection persists; hex is normalised")
    let data = try XCTUnwrap(defaults.data(forKey: ColorPresetStore.defaultsKey))
    XCTAssertEqual(try JSONDecoder().decode(PresetRow<ColorPreset>.self, from: data).items, store.colors)
  }

  func testRemovingTheSelectedColourMovesTheSelectionAndTheLastOneStays() {
    let store = ColorPresetStore(defaults: defaults)
    store.select(id: store.colors[3].id)
    store.remove(id: store.colors[3].id)
    XCTAssertEqual(store.selected?.displayName, "blue", "the neighbour")
    for preset in store.colors { store.remove(id: preset.id) }
    XCTAssertEqual(store.colors.count, 1, "the pen always has a colour")
    XCTAssertFalse(store.canRemove)
    XCTAssertEqual(ColorPresetStore(defaults: defaults).colors.count, 1)
  }

  func testAddVariantTurnsTheHueAndTheRowHasALimit() {
    let store = ColorPresetStore(defaults: defaults)
    let variant = store.addVariant()
    XCTAssertNotNil(variant)
    XCTAssertEqual(store.selected, variant)
    XCTAssertGreaterThan(HSB(hex: variant!.hex).saturation, 0.5, "white has no hue: the variant is a real colour")
    while store.addVariant() != nil {}
    XCTAssertEqual(store.colors.count, ColorPresetStore.limit)
    XCTAssertTrue(store.isFull)
    XCTAssertNil(store.add(hex: "#123456"))
    XCTAssertEqual(Set(store.colors.map(\.hex)).count, store.colors.count, "no duplicates")
  }

  func testWidthsAreEditableClampedAndPersistPerKind() throws {
    let pen = WidthPresetStore(kind: .pen, defaults: defaults)
    let thick = pen.widths[2]
    pen.select(id: thick.id)
    pen.update(id: thick.id, width: 99)
    XCTAssertEqual(pen.selectedWidth, WidthPresetStore.widthRange.upperBound, "clamped to the slider")
    let relaunched = WidthPresetStore(kind: .pen, defaults: defaults)
    XCTAssertEqual(relaunched.widths.map(\.width), [2, 5, 20])
    XCTAssertEqual(relaunched.selected?.id, thick.id)
    XCTAssertEqual(WidthPresetStore(kind: .highlighter, defaults: defaults).widths.map(\.width), [3, 5, 8], "the highlighter's set is separate")
  }

  func testCorruptStorageFallsBackToTheDefaults() {
    defaults.set(Data("not json".utf8), forKey: ColorPresetStore.defaultsKey)
    defaults.set(Data("not json".utf8), forKey: WidthPresetStore.Kind.pen.defaultsKey)
    XCTAssertEqual(ColorPresetStore(defaults: defaults).colors.count, 4)
    XCTAssertEqual(WidthPresetStore(kind: .pen, defaults: defaults).widths.map(\.width), [2, 5, 10])
  }

  // MARK: Migration of round 2's combined presets

  func testCombinedPresetsMigrateIntoDeduplicatedColoursAndWidths() throws {
    try legacy([
      LegacyToolPreset(nib: .fountain, colorHex: "#F3F3F3", width: 5),
      LegacyToolPreset(nib: .fountain, colorHex: "#f7b382", width: 5),
      LegacyToolPreset(nib: .calligraphy, colorHex: "#F3F3F3", width: 3),
      LegacyToolPreset(nib: .monoline, colorHex: "#123456", width: 12),
      LegacyToolPreset(nib: .highlighter, colorHex: "#FFE066", width: 4),
      LegacyToolPreset(nib: .highlighter, colorHex: "#ffe066", width: 4),
    ])
    defaults.set("#123456", forKey: ColorPresetStore.legacyColorKey)
    defaults.set(11.0, forKey: WidthPresetStore.legacyWidthKey)

    let colors = ColorPresetStore(defaults: defaults)
    XCTAssertEqual(colors.colors.map(\.hex), ["#F3F3F3", "#F7B382", "#123456", "#FFE066"], "every colour once, in order")
    XCTAssertEqual(colors.selectedHex, "#123456", "the pen in hand keeps its colour")
    let pen = WidthPresetStore(kind: .pen, defaults: defaults)
    XCTAssertEqual(pen.widths.map(\.width), [3, 5, 12], "the pens' widths, deduplicated and sorted")
    XCTAssertEqual(pen.selectedWidth, 12, "the nearest to the width in hand")
    let highlighter = WidthPresetStore(kind: .highlighter, defaults: defaults)
    XCTAssertEqual(highlighter.widths.map(\.width), [3, 4, 5], "the highlighter's width, topped up from its defaults")

    // Once: the new rows win on the next launch, edits and all.
    colors.remove(id: colors.colors[0].id)
    XCTAssertEqual(ColorPresetStore(defaults: defaults).colors.map(\.hex), ["#F7B382", "#123456", "#FFE066"])
  }

  func testTheShippedCombinedDefaultsMigrateToTheNewDefaults() throws {
    try legacy(["#F3F3F3", "#F7B382", "#65B4F1", "#FC7E9C"].map { LegacyToolPreset(nib: .fountain, colorHex: $0, width: 5) })
    XCTAssertEqual(ColorPresetStore(defaults: defaults).colors.map(\.displayName), ["white", "orange", "blue", "pink"])
    XCTAssertEqual(WidthPresetStore(kind: .pen, defaults: defaults).widths.map(\.width), [2, 5, 10])
  }

  func testManyLegacyWidthsThinToSmallestMiddleLargestAndAnEmptyListGivesTheDefaults() throws {
    try legacy([1, 2, 4, 8, 16].map { LegacyToolPreset(nib: .fountain, colorHex: "#000000", width: $0) })
    XCTAssertEqual(WidthPresetStore(kind: .pen, defaults: defaults).widths.map(\.width), [1, 4, 16])
    XCTAssertEqual(ColorPresetStore(defaults: defaults).colors.map(\.hex), ["#000000"])

    defaults.removePersistentDomain(forName: suiteName)
    try legacy([])
    XCTAssertEqual(ColorPresetStore(defaults: defaults).colors.count, 4, "a removed-everything row migrates to the defaults")
  }

  // MARK: Colour wheel, pens

  func testColourWheelRoundTripsHex() {
    for hex in ["#F7B382", "#65B4F1", "#FC7E9C", "#15803D", "#000000", "#FFFFFF"] {
      XCTAssertEqual(HSB(hex: hex).hex, hex)
    }
    XCTAssertEqual(HSB(hue: 0, saturation: 1, brightness: 1).hex, "#FF0000")
    XCTAssertEqual(HSB(hue: 1.0 / 3, saturation: 1, brightness: 1).hex, "#00FF00")
    XCTAssertEqual(HSB(hue: 0.5, saturation: 0, brightness: 1).hex, "#FFFFFF", "the wheel's centre is white")
  }

  func testPenToolsPerNib() {
    XCTAssertEqual(PenFactory.tool(for: Pen(nib: .calligraphy, colorHex: "#65B4F1", width: 5), displayScale: 1).inkType, .fountainPen)
    XCTAssertEqual(PenFactory.tool(for: Pen(nib: .highlighter, colorHex: "#FFE066", width: 4), displayScale: 1).inkType, .marker)
  }

  func testNotebookPenIsTheSelectedColourTimesTheSelectedWidth() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-presets-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    // The nib lives in the standard defaults; put the user's back after.
    let saved = UserDefaults.standard.object(forKey: "ravenh.nib")
    addTeardownBlock { UserDefaults.standard.set(saved, forKey: "ravenh.nib") }
    let app = try AppModel(root: root, session: MockServer.session)
    let hnote = try app.repo.createHnote(title: "presets")
    let model = NotebookModel(
      hnoteId: hnote.id, app: app,
      colors: ColorPresetStore(defaults: defaults),
      penWidths: WidthPresetStore(kind: .pen, defaults: defaults),
      highlighterWidths: WidthPresetStore(kind: .highlighter, defaults: defaults),
      highlighterColors: ColorPresetStore.highlighter(defaults: defaults),
      prefs: InkPreferences(defaults: defaults))
    model.nib = .fountain
    model.tool = .eraser
    let pink = try XCTUnwrap(model.colors.colors.first { $0.displayName == "pink" })
    model.selectColor(pink)
    XCTAssertEqual(model.tool, .pen, "a swatch picks up the pen")
    XCTAssertEqual(model.currentPen, Pen(nib: .fountain, colorHex: pink.hex, width: 5))

    // Width and colour change independently.
    model.selectWidth(model.penWidths.widths[2])
    XCTAssertEqual(model.currentPen, Pen(nib: .fountain, colorHex: pink.hex, width: 10))
    model.editWidth(7.5)
    XCTAssertEqual(model.penWidths.widths.map(\.width), [2, 5, 7.5], "the slider resizes the selected width")
    model.editColor("#00ff00")
    XCTAssertEqual(model.currentPen, Pen(nib: .fountain, colorHex: "#00FF00", width: 7.5), "the wheel recolours the selected swatch")
    XCTAssertFalse(model.colors.colors.contains { $0.hex == pink.hex })

    // The highlighter is its own tool (D5) with its own widths AND colours.
    model.tool = .highlighter
    XCTAssertEqual(model.strokeWidth, 5)
    model.selectWidth(model.highlighterWidths.widths[0])
    let highlight = model.highlighterColors.selectedHex
    XCTAssertEqual(model.currentPen, Pen(nib: .highlighter, colorHex: highlight, width: 3))
    XCTAssertNotEqual(highlight, "#00FF00", "the highlighter keeps its own colour")
    XCTAssertEqual(model.penWidths.selectedWidth, 7.5, "the pens' width is untouched")
    model.tool = .pen
    XCTAssertEqual(model.strokeWidth, 7.5)
    XCTAssertEqual(model.currentPen, Pen(nib: .fountain, colorHex: "#00FF00", width: 7.5), "back to the pen: its colour and width")
    // The old marker "nib" now means the highlighter tool.
    model.nib = .highlighter
    XCTAssertEqual(model.tool, .highlighter)
    XCTAssertEqual(model.nib, .fountain)
    model.tool = .pen

    let added = try XCTUnwrap(model.addColor())
    XCTAssertEqual(model.color, added.hex)
    model.removeColor(added)
    XCTAssertEqual(model.colors.colors.count, 4)
    model.leave()
  }
}
