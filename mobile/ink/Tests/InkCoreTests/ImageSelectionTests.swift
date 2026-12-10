import XCTest
import simd
@testable import InkCore

/// Images through the lasso, the commands and the clipboard: the same selection state, transform and undo as strokes; strokes win a tap;
/// images are under the ink; a mixed selection moves as one.
final class ImageSelectionTests: XCTestCase {
  struct Rig {
    let document: Document
    let layout: NotebookLayout
    let strokes: StrokeStore
    let images: ImageStore
    let content: NotebookContent
    let commands: CommandStack
    let controller: SelectionController
    let clipboard: MemoryClipboard
    var first: PageFrame { layout.frames[0] }
    var second: PageFrame { layout.frames[1] }
  }

  func makeRig() -> Rig {
    let document = Document(pageCount: 2)
    let layout = NotebookLayout(document: document)
    let strokes = StrokeStore()
    var counter: UInt64 = 100
    let images = ImageStore(makeID: { counter += 1; return counter })
    let content = NotebookContent(strokes: strokes, images: images)
    let commands = CommandStack(content: content)
    let clipboard = MemoryClipboard()
    let controller = SelectionController(content: content, commands: commands, layout: { layout }, clipboard: clipboard)
    controller.schedule = { $0() }
    return Rig(document: document, layout: layout, strokes: strokes, images: images, content: content, commands: commands, controller: controller, clipboard: clipboard)
  }

  func asset(_ n: UInt8 = 1) -> AssetID { AssetID(bytes: [UInt8](repeating: n, count: 32))! }

  /// An image 200 x 100 units (400 x 200 pixels) with its middle at (x, y), added on top of the page's images.
  @discardableResult
  func addImage(_ rig: Rig, x: Double = 200, y: Double = 200, width: Double = 200, on frame: PageFrame? = nil, asset n: UInt8 = 1) -> ImageItem {
    let item = ImageItem(id: rig.images.makeImageID(), asset: asset(n), pixelWidth: 400, pixelHeight: 200, center: Vec2(x, y), width: width)
    rig.images.append([item], to: (frame ?? rig.first).id)
    return item
  }

  @discardableResult
  func addStroke(_ rig: Rig, from a: Vec2, to b: Vec2, on frame: PageFrame? = nil) -> Stroke {
    let stroke = Stroke(id: rig.strokes.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(a, radius: 1.5), to: StrokeNode(b, radius: 1.5)))
    rig.strokes.append(stroke, to: (frame ?? rig.first).id)
    return stroke
  }

  func list(_ rig: Rig, _ frame: PageFrame? = nil) -> [ImageItem] { rig.images.images(on: (frame ?? rig.first).id) }

  func square(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [Vec2] { [Vec2(x0, y0), Vec2(x1, y0), Vec2(x1, y1), Vec2(x0, y1)] }

  // MARK: Insert

  func testInsertPlacesTheImageCentredFittedAndSelectedInOneUndoStep() throws {
    let rig = makeRig()
    let point = rig.first.rect.origin + Vec2(297.5, 421)
    XCTAssertTrue(rig.controller.insertImage(asset: asset(), pixelWidth: 4032, pixelHeight: 3024, centredAt: point))
    let item = try XCTUnwrap(list(rig).first)
    XCTAssertEqual(item.width, 357, accuracy: 1e-9, "60 % of a 595-unit page")
    XCTAssertEqual(item.center.x, 297.5, accuracy: 1e-9)
    XCTAssertEqual(item.center.y, 421, accuracy: 1e-9)
    XCTAssertEqual(rig.controller.selection?.imageCount, 1, "selected at once, so it can be moved and resized")
    XCTAssertEqual(rig.commands.undoCount, 1)
    XCTAssertEqual(rig.commands.nextUndoName, "image")
    rig.commands.undo()
    XCTAssertTrue(list(rig).isEmpty)
    XCTAssertNil(rig.controller.selection)
    rig.commands.redo()
    XCTAssertEqual(list(rig), [item], "redo puts the very same image back")
  }

  func testInsertNearAPageEdgeIsKeptOnThePage() throws {
    let rig = makeRig()
    XCTAssertTrue(rig.controller.insertImage(asset: asset(), pixelWidth: 1000, pixelHeight: 1000, centredAt: rig.first.rect.origin + Vec2(5, 5)))
    let item = try XCTUnwrap(list(rig).first)
    XCTAssertGreaterThanOrEqual(item.bounds.minX, 0)
    XCTAssertGreaterThanOrEqual(item.bounds.minY, 0)
  }

  func testInsertOnTheSecondPageGoesToTheSecondPage() throws {
    let rig = makeRig()
    XCTAssertTrue(rig.controller.insertImage(asset: asset(), pixelWidth: 800, pixelHeight: 600, centredAt: rig.second.rect.origin + Vec2(300, 400)))
    XCTAssertTrue(list(rig).isEmpty)
    XCTAssertEqual(list(rig, rig.second).count, 1)
  }

  // MARK: Selecting

  func testAStrokeOverAnImageWinsTheTapAndTheImageIsTheFallback() throws {
    let rig = makeRig()
    let image = addImage(rig)   // 100...300 x 150...250
    let stroke = addStroke(rig, from: Vec2(120, 200), to: Vec2(280, 200))
    XCTAssertTrue(rig.controller.select(tapAt: Vec2(200, 200), reach: 4, on: rig.first))
    XCTAssertEqual(rig.controller.selection?.strokeSets.first?.strokes.map { $0.id }, [stroke.id])
    XCTAssertNil(rig.controller.selection?.imageSets.first, "ink wins the tap")
    XCTAssertTrue(rig.controller.select(tapAt: Vec2(200, 170), reach: 4, on: rig.first))
    XCTAssertEqual(rig.controller.selection?.imageSets.first?.images.map { $0.id }, [image.id], "where there is no ink, the image")
    XCTAssertTrue(rig.controller.selection?.strokeSets.isEmpty ?? false)
    XCTAssertFalse(rig.controller.select(tapAt: Vec2(450, 600), reach: 4, on: rig.first), "empty paper clears")
    XCTAssertNil(rig.controller.selection)
  }

  func testATapPicksTheTopmostOfTwoOverlappingImages() throws {
    let rig = makeRig()
    addImage(rig, x: 200, y: 200)
    let top = addImage(rig, x: 240, y: 200, asset: 2)
    XCTAssertTrue(rig.controller.select(tapAt: Vec2(250, 200), reach: 2, on: rig.first))
    XCTAssertEqual(rig.controller.selection?.imageSets.first?.images.map { $0.id }, [top.id], "among images the newest is on top")
  }

  func testALoopSelectsAnImageWhenAtLeastHalfItsAreaIsInside() throws {
    let rig = makeRig()
    addImage(rig)   // 100...300 x 150...250
    XCTAssertFalse(rig.controller.select(loop: square(0, 100, 190, 300), on: rig.first), "45 % of it is inside: not selected")
    XCTAssertTrue(rig.controller.select(loop: square(0, 100, 215, 300), on: rig.first), "57 % is inside: selected")
    XCTAssertEqual(rig.controller.selection?.imageCount, 1)
    XCTAssertFalse(rig.controller.select(loop: square(0, 100, 300, 195), on: rig.first), "the top 45 % of the height")
  }

  func testALoopSelectsATurnedImageByItsAreaNotByItsBox() throws {
    let rig = makeRig()
    let item = ImageItem(id: rig.images.makeImageID(), asset: asset(), pixelWidth: 400, pixelHeight: 200, center: Vec2(200, 200), width: 200, angle: .pi / 4)
    rig.images.append([item], to: rig.first.id)
    // Its box is about 212 x 212 but the picture fills half of it: a loop over the box's left 30 % holds little of the picture.
    XCTAssertFalse(rig.controller.select(loop: square(0, 0, 150, 400), on: rig.first))
    XCTAssertTrue(rig.controller.select(loop: square(0, 0, 400, 400), on: rig.first))
  }

  func testALoopOverImagesAndInkSelectsBothInZOrder() throws {
    let rig = makeRig()
    let image = addImage(rig)
    let stroke = addStroke(rig, from: Vec2(120, 200), to: Vec2(280, 200))
    XCTAssertTrue(rig.controller.select(loop: square(50, 100, 350, 300), on: rig.first))
    let selection = try XCTUnwrap(rig.controller.selection)
    XCTAssertEqual(selection.sets.map { $0.kind.rawValue }, ["images", "strokes"], "the lower kind first")
    XCTAssertEqual(selection.count, 2)
    XCTAssertEqual(selection.imageSets.first?.images.map { $0.id }, [image.id])
    XCTAssertEqual(selection.strokeSets.first?.strokes.map { $0.id }, [stroke.id])
    XCTAssertEqual(selection.bounds.minX, 100, accuracy: 1e-9, "one box holds both")
  }

  // MARK: Moving

  func testMovingAnImageIsOneEditThatBringsItToTheFrontOfTheImagesAndUndoIsExact() throws {
    let rig = makeRig()
    let a = addImage(rig, x: 150, y: 150)
    let b = addImage(rig, x: 400, y: 400, asset: 2)
    XCTAssertTrue(rig.controller.select(tapAt: Vec2(150, 150), reach: 2, on: rig.first))
    rig.controller.beginDrag()
    XCTAssertTrue(rig.controller.state.isLifted)
    XCTAssertEqual(rig.commands.undoCount, 0, "nothing is committed while it follows the finger")
    XCTAssertEqual(list(rig), [a, b], "and the store holds the image where it was")
    rig.controller.updateDrag(.translation(Vec2(30, 20)))
    rig.controller.endDrag(name: "move")
    XCTAssertEqual(rig.commands.undoCount, 1)
    XCTAssertEqual(rig.commands.nextUndoName, "move")
    XCTAssertEqual(list(rig).map { $0.id }, [b.id, a.id], "the moved image is on top of the other")
    let moved = list(rig)[1]
    XCTAssertEqual(moved.center.x, 180, accuracy: 1e-9)
    XCTAssertEqual(moved.center.y, 170, accuracy: 1e-9)
    XCTAssertEqual(moved.width, a.width)
    XCTAssertEqual(rig.controller.selection?.imageSets.first?.images, [moved], "still selected, as moved")
    rig.commands.undo()
    XCTAssertEqual(list(rig), [a, b], "undo: the same images in the same order")
    rig.commands.redo()
    XCTAssertEqual(list(rig).map { $0.id }, [b.id, a.id])
  }

  func testResizingKeepsTheAspectAndTurningAddsToTheAngle() throws {
    let rig = makeRig()
    let image = addImage(rig)   // 100...300 x 150...250
    XCTAssertTrue(rig.controller.select(tapAt: Vec2(200, 200), reach: 2, on: rig.first))
    let selection = try XCTUnwrap(rig.controller.selection)
    let grow = try XCTUnwrap(SelectionGesture(handle: .corner(2), base: selection.bounds, start: Vec2(300, 250), smallestScale: selection.smallestScale))
    rig.controller.beginDrag()
    rig.controller.updateDrag(grow.transform(at: Vec2(500, 350)))   // twice as far from the top-left corner
    rig.controller.endDrag(name: "resize")
    let resized = try XCTUnwrap(list(rig).first)
    XCTAssertEqual(resized.width, image.width * 2, accuracy: 1e-9)
    XCTAssertEqual(resized.height, image.height * 2, accuracy: 1e-9)
    XCTAssertEqual(resized.bounds.minX, 100, accuracy: 1e-9, "the corner opposite the handle did not move")
    XCTAssertEqual(resized.bounds.minY, 150, accuracy: 1e-9)

    let box = try XCTUnwrap(rig.controller.selection).bounds
    let turn = try XCTUnwrap(SelectionGesture(kind: .rotate, base: box, start: Vec2(box.mid.x, box.minY - 40)))
    rig.controller.beginDrag()
    rig.controller.updateDrag(turn.transform(at: Vec2(box.mid.x + 40, box.mid.y)))   // a quarter turn clockwise
    rig.controller.endDrag(name: "rotate")
    let turned = try XCTUnwrap(list(rig).first)
    XCTAssertEqual(turned.angle, .pi / 2, accuracy: 1e-9)
    XCTAssertEqual(turned.width, resized.width, accuracy: 1e-9)
    XCTAssertEqual(rig.commands.undoCount, 2)
  }

  func testAnImageCannotBeShrunkBelowTwelveUnits() throws {
    let rig = makeRig()
    addImage(rig, width: 100)
    XCTAssertTrue(rig.controller.select(tapAt: Vec2(200, 200), reach: 2, on: rig.first))
    let selection = try XCTUnwrap(rig.controller.selection)
    XCTAssertEqual(selection.smallestScale, 12 / 100, accuracy: 1e-9)
    let gesture = try XCTUnwrap(SelectionGesture(handle: .corner(2), base: selection.bounds, start: Vec2(250, 225), smallestScale: selection.smallestScale))
    XCTAssertEqual(gesture.transform(at: Vec2(150, 175)).scale, 0.12, accuracy: 1e-9, "dragged onto the opposite corner: the floor")
  }

  func testAMixedSelectionMovesAsOneCommandAndUndoesAsOne() throws {
    let rig = makeRig()
    let image = addImage(rig)
    let stroke = addStroke(rig, from: Vec2(120, 200), to: Vec2(280, 200))
    let other = addStroke(rig, from: Vec2(400, 500), to: Vec2(450, 520))
    XCTAssertTrue(rig.controller.select(loop: square(50, 100, 350, 300), on: rig.first))
    rig.controller.beginDrag()
    rig.controller.updateDrag(.translation(Vec2(60, 40)))
    rig.controller.endDrag(name: "move")
    XCTAssertEqual(rig.commands.undoCount, 1, "ONE undo step for both kinds")
    let movedImage = try XCTUnwrap(list(rig).first)
    XCTAssertEqual(movedImage.center.x, image.center.x + 60, accuracy: 1e-9)
    let movedStroke = try XCTUnwrap(rig.strokes.strokes(on: rig.first.id)?.stroke(stroke.id))
    XCTAssertEqual(Double(movedStroke.nodes[0].x), 180, accuracy: 1e-4)
    XCTAssertEqual(rig.strokes.strokes(on: rig.first.id)?.stroke(other.id), other, "what was not selected did not move")
    XCTAssertEqual(rig.controller.selection?.count, 2)
    rig.commands.undo()
    XCTAssertEqual(list(rig), [image])
    XCTAssertEqual(rig.strokes.strokes(on: rig.first.id)?.strokes, [stroke, other])
  }

  func testAMixedSelectionResizesAboutOneCornerAndScalesBothKinds() throws {
    let rig = makeRig()
    let image = addImage(rig)
    let stroke = addStroke(rig, from: Vec2(120, 200), to: Vec2(280, 200))
    XCTAssertTrue(rig.controller.select(loop: square(50, 100, 350, 300), on: rig.first))
    let box = try XCTUnwrap(rig.controller.selection).bounds
    let corners = Similarity2D.identity.corners(of: box)
    rig.controller.beginDrag()
    rig.controller.updateDrag(.scale(0.5, about: corners[0]))
    rig.controller.endDrag(name: "resize")
    let scaledImage = try XCTUnwrap(list(rig).first)
    XCTAssertEqual(scaledImage.width, image.width / 2, accuracy: 1e-9)
    let scaledStroke = try XCTUnwrap(rig.strokes.strokes(on: rig.first.id)?.stroke(stroke.id))
    XCTAssertEqual(Double(scaledStroke.nodes[0].r), 0.75, accuracy: 1e-5, "ink's radii scale with the image")
  }

  func testDraggingAcrossToTheNextPageMovesTheImageThere() throws {
    let rig = makeRig()
    let image = addImage(rig, x: 300, y: 700)
    XCTAssertTrue(rig.controller.select(tapAt: Vec2(300, 700), reach: 2, on: rig.first))
    let drop = rig.second.rect.origin - rig.first.rect.origin + Vec2(0, 60)   // the middle ends up on page 2
    rig.controller.beginDrag()
    rig.controller.updateDrag(.translation(drop))
    XCTAssertEqual(rig.controller.state.targetPage, rig.second.id)
    rig.controller.endDrag(name: "move")
    XCTAssertTrue(list(rig).isEmpty)
    let landed = try XCTUnwrap(list(rig, rig.second).first)
    XCTAssertEqual(landed.id, image.id)
    XCTAssertEqual(landed.center.x, 300, accuracy: 1e-6, "in the next page's own units")
    XCTAssertEqual(landed.center.y, 760, accuracy: 1e-6)
    XCTAssertEqual(rig.controller.selection?.page, rig.second.id)
    rig.commands.undo()
    XCTAssertEqual(list(rig), [image])
    XCTAssertTrue(list(rig, rig.second).isEmpty)
  }

  func testLiftingAnImageHidesItFromItsPageAndNothingElse() throws {
    let rig = makeRig()
    let image = addImage(rig)
    addImage(rig, x: 450, y: 600, asset: 2)
    let stroke = addStroke(rig, from: Vec2(120, 200), to: Vec2(280, 200))
    XCTAssertTrue(rig.controller.select(tapAt: Vec2(200, 170), reach: 2, on: rig.first))
    XCTAssertTrue(rig.controller.state.hidden(.images, on: rig.first.id).isEmpty)
    rig.controller.beginDrag()
    XCTAssertEqual(rig.controller.state.hidden(.images, on: rig.first.id), [image.id.raw])
    XCTAssertTrue(rig.controller.state.hidden(.strokes, on: rig.first.id).isEmpty, "the ink stays where it is")
    XCTAssertNotNil(rig.strokes.strokes(on: rig.first.id)?.stroke(stroke.id))
    rig.controller.cancelDrag()
    XCTAssertTrue(rig.controller.state.hidden(.images, on: rig.first.id).isEmpty)
  }

  // MARK: Actions

  func testDeleteCutCopyPasteAndDuplicateAreOneUndoStepEach() throws {
    let rig = makeRig()
    let image = addImage(rig)
    let stroke = addStroke(rig, from: Vec2(120, 200), to: Vec2(280, 200))
    XCTAssertTrue(rig.controller.select(loop: square(50, 100, 350, 300), on: rig.first))

    XCTAssertTrue(rig.controller.duplicate())
    XCTAssertEqual(rig.commands.undoCount, 1)
    XCTAssertEqual(list(rig).count, 2)
    let copy = try XCTUnwrap(list(rig).last)
    XCTAssertNotEqual(copy.id, image.id)
    XCTAssertEqual(copy.asset, image.asset, "a duplicate shares the file")
    XCTAssertEqual(copy.center.x, image.center.x + 24, accuracy: 1e-9)
    XCTAssertEqual(rig.controller.selection?.count, 2, "the copy is what is selected")
    rig.commands.undo()
    XCTAssertEqual(list(rig), [image])

    XCTAssertTrue(rig.controller.select(loop: square(50, 100, 350, 300), on: rig.first))
    XCTAssertTrue(rig.controller.cut())
    XCTAssertTrue(list(rig).isEmpty)
    XCTAssertEqual(rig.strokes.strokeCount(on: rig.first.id), 0)
    XCTAssertEqual(rig.commands.undoCount, 1, "cut is the delete's step")
    XCTAssertTrue(rig.controller.hasClip)
    XCTAssertTrue(rig.controller.paste(at: rig.first.rect.origin + Vec2(200, 200)))
    let pasted = try XCTUnwrap(list(rig).first)
    XCTAssertNotEqual(pasted.id, image.id, "a paste is a new image")
    XCTAssertEqual(pasted.asset, image.asset)
    XCTAssertEqual(pasted.width, image.width)
    XCTAssertEqual(rig.strokes.strokeCount(on: rig.first.id), 1)
    XCTAssertEqual(rig.controller.selection?.count, 2)
    rig.commands.undo()
    XCTAssertTrue(list(rig).isEmpty)
    rig.commands.undo()   // the cut
    XCTAssertEqual(list(rig), [image])
    XCTAssertEqual(rig.strokes.strokes(on: rig.first.id)?.strokes, [stroke])

    XCTAssertTrue(rig.controller.select(tapAt: Vec2(200, 170), reach: 2, on: rig.first))
    XCTAssertTrue(rig.controller.delete())
    XCTAssertTrue(list(rig).isEmpty)
    rig.commands.undo()
    XCTAssertEqual(list(rig), [image])
  }

  func testAPasteAfterTheClipboardWasWrittenOnAnotherPageLandsOnThePageAtThePoint() throws {
    let rig = makeRig()
    addImage(rig)
    XCTAssertTrue(rig.controller.select(tapAt: Vec2(200, 170), reach: 2, on: rig.first))
    XCTAssertTrue(rig.controller.copy())
    XCTAssertTrue(rig.controller.paste(at: rig.second.rect.origin + Vec2(300, 300)))
    XCTAssertEqual(list(rig, rig.second).count, 1)
    XCTAssertEqual(list(rig, rig.second)[0].center.x, 300, accuracy: 1e-9)
  }

  func testAPictureFromAnotherAppIsHandedToTheImporterWhenThereIsNoInkClip() {
    let rig = makeRig()
    var received: (Data, Vec2)?
    rig.controller.pasteImage = { received = ($0, $1) }
    XCTAssertFalse(rig.controller.hasClip)
    rig.clipboard.foreignImage = Data([1, 2, 3])
    XCTAssertTrue(rig.controller.hasClip, "a picture is on offer")
    XCTAssertTrue(rig.controller.paste(at: Vec2(40, 50)))
    XCTAssertEqual(received?.0, Data([1, 2, 3]))
    XCTAssertEqual(received?.1, Vec2(40, 50))
  }

  // MARK: The clip archive

  func testTheImageClipSurvivesTheArchiveBitForBit() throws {
    let a = ImageItem(id: ImageID(5), asset: asset(3), pixelWidth: 4032, pixelHeight: 3024, center: Vec2(123.456789012345, -0.1), width: 357.25, angle: 1.2345678901234567)
    let clip = ImageClip(images: [a, a.copy(id: ImageID(6), offset: Vec2(10, 10))])
    let data = ClipboardArchive.encode([clip])
    let back = try ClipboardArchive.decode(data, registry: .standard())
    let decoded = try XCTUnwrap(back[0] as? ImageClip)
    XCTAssertEqual(decoded.images.count, 2)
    for (x, y) in zip(clip.images, decoded.images) {
      XCTAssertEqual(x.asset, y.asset)
      XCTAssertEqual(x.center, y.center)
      XCTAssertEqual(x.width, y.width)
      XCTAssertEqual(x.angle, y.angle)
      XCTAssertEqual(x.pixelWidth, y.pixelWidth)
    }
    XCTAssertEqual(ClipboardArchive.encode(back), data)
  }

  func testABuildThatKnowsNoImagesSkipsThemAndReadsTheInkNextToThem() throws {
    let image = ImageClip(images: [ImageItem(id: ImageID(5), asset: asset(), pixelWidth: 10, pixelHeight: 10, center: .zero, width: 10)])
    let ink = StrokeClip(strokes: [Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: [StrokeNode(Vec2(1, 1), radius: 1)])])
    let data = ClipboardArchive.encode([image, ink])
    let old = PageItemRegistry(handlers: [StrokeItemHandler()])
    let items = try ClipboardArchive.decode(data, registry: old)
    XCTAssertEqual(items.map { $0.kind.rawValue }, ["strokes"], "the image is skipped, the ink is not lost")
    XCTAssertThrowsError(try ClipboardArchive.decode(ClipboardArchive.encode([image]), registry: old)) {
      XCTAssertEqual($0 as? ClipboardArchive.Failure, .nothingToPaste)
    }
  }

  func testADamagedImageClipIsRefused() throws {
    var w = ByteWriter()
    w.u8(1)
    w.varint(1)
    w.bytes(Data(repeating: 1, count: 32))
    w.varint(0)   // zero pixels wide
    w.varint(10)
    for _ in 0..<4 { w.f64(1) }
    XCTAssertThrowsError(try ImageClip.decode(w.data))
    XCTAssertThrowsError(try ImageClip.decode(Data([2])), "a newer version")
  }

  // MARK: Order and eraser

  func testTheStandardRegistryPutsImagesUnderTheInk() {
    let kinds = PageItemRegistry.standard().handlers.map { $0.kind.rawValue }
    XCTAssertEqual(kinds, ["images", "strokes"])
  }

  func testTheEraserNeverTouchesAnImage() throws {
    let rig = makeRig()
    let image = addImage(rig)
    let stroke = addStroke(rig, from: Vec2(120, 200), to: Vec2(280, 200))
    let box = Camera(centre: Vec2(297.5, 440), zoom: 1.4, viewport: Vec2(834, 1194))
    let eraser = EraserConfigurationStore()
    eraser.configuration = EraserConfiguration(size: 30, mode: .stroke)
    let environment = ToolEnvironment(
      store: rig.strokes, commands: rig.commands, configuration: PenConfigurationStore(defaults: UserDefaults(suiteName: "ink-image-eraser-\(UUID().uuidString)")!),
      layout: { rig.layout }, camera: { _ in box }, eraser: eraser, cursor: ToolCursor(), selection: rig.controller)
    let tool = EraserTool(environment)
    func sample(_ p: Vec2, _ t: TimeInterval) -> ViewSample { ViewSample(position: box.viewPoint(fromNotebook: rig.first.rect.origin + p), time: t, force: 0.3, hasForce: true) }
    // Over the stroke and across the whole image.
    tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(Vec2(100, 200), 100)]))
    tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(Vec2(200, 200), 100.01), sample(Vec2(300, 200), 100.02)]))
    tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(Vec2(300, 200), 100.03)]))
    XCTAssertEqual(list(rig), [image], "the image is exactly as it was")
    XCTAssertNil(rig.strokes.strokes(on: rig.first.id)?.index(of: stroke.id), "the ink over it was erased as usual")
    XCTAssertEqual(rig.commands.undoCount, 1)
    rig.commands.undo()
    XCTAssertEqual(rig.strokes.strokes(on: rig.first.id)?.strokes, [stroke])
    XCTAssertEqual(list(rig), [image])
  }
}
