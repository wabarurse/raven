import XCTest
import simd
@testable import InkCore

/// Cropping a picture: the crop rectangle's maths, the picture staying where it is on the page, persistence (a crop survives a file and a copy,
/// a file without one loads whole), the controller's commit / undo / cancel, the crop frame's hit-testing and the lasso dragging its handles.
final class CropTests: XCTestCase {
  func asset(_ n: UInt8 = 1) -> AssetID { AssetID(bytes: [UInt8](repeating: n, count: 32))! }
  func image(angle: Double = 0, crop: CropRect = .full) -> ImageItem {
    ImageItem(id: ImageID(7), asset: asset(), pixelWidth: 400, pixelHeight: 200, center: Vec2(300, 300), width: 200, angle: angle, crop: crop)
  }

  // MARK: The rectangle

  func testHandlesDragTheirSidesAndKeepAMinimumAndStayInsideThePicture() {
    let full = CropRect.full
    XCTAssertEqual(full.dragging(.corner(0), to: 0.25, 0.4), CropRect(x0: 0.25, y0: 0.4, x1: 1, y1: 1))
    XCTAssertEqual(full.dragging(.corner(2), to: 0.5, 0.5), CropRect(x0: 0, y0: 0, x1: 0.5, y1: 0.5))
    XCTAssertEqual(full.dragging(.edge(3), to: 0.3, 0), CropRect(x0: 0.3, y0: 0, x1: 1, y1: 1))
    XCTAssertEqual(full.dragging(.edge(2), to: 0, 0.6), CropRect(x0: 0, y0: 0, x1: 1, y1: 0.6))
    let past = full.dragging(.corner(0), to: 5, 5)
    XCTAssertEqual(past.width, CropRect.minimumSide, accuracy: 1e-12, "dragged past the opposite side: a minimum, not nothing or inverted")
    XCTAssertTrue(full.dragging(.corner(0), to: -3, -3).isFull, "dragged outside the picture: the picture's own edge")
    let inner = CropRect(x0: 0.2, y0: 0.2, x1: 0.6, y1: 0.6)
    let panned = inner.moved(byU: 0.1, v: -0.5)
    XCTAssertEqual([panned.x0, panned.y0, panned.x1, panned.y1][0], 0.3, accuracy: 1e-12)
    XCTAssertEqual(panned.y0, 0, accuracy: 1e-12, "the window pans and stops at the picture's edge")
    XCTAssertEqual(panned.width, 0.4, accuracy: 1e-12)
    XCTAssertEqual(panned.height, 0.4, accuracy: 1e-12)
    XCTAssertTrue(CropRect.full.isValid)
    XCTAssertFalse(CropRect(x0: 0.5, y0: 0, x1: 0.52, y1: 1).isValid)
    XCTAssertFalse(CropRect(x0: -0.1, y0: 0, x1: 1, y1: 1).isValid)
  }

  // MARK: The picture on the page

  func testCroppingKeepsThePartThatShowsExactlyWhereItWasAndWideningBringsTheEdgesBack() {
    for angle in [0.0, 0.6, -1.2] {
      let whole = image(angle: angle)
      let cropped = whole.cropped(to: CropRect(x0: 0.25, y0: 0.5, x1: 0.75, y1: 1))
      XCTAssertEqual(cropped.width, 100, accuracy: 1e-9, "half the width of 200")
      XCTAssertEqual(cropped.height, 50, accuracy: 1e-9, "half the height of 100")
      // The point of the picture at (0.5, 0.75) is where it was: the window's middle.
      let (u, v) = whole.axes
      let was = whole.center + u * 0 + v * (0.25 * whole.height)
      XCTAssertEqual(simd_distance(cropped.center, was), 0, accuracy: 1e-9, "the shown part did not move (angle \(angle))")
      // Its corners are corners of the picture's own quarter.
      XCTAssertEqual(simd_distance(cropped.corners[0], whole.center + u * (-0.25 * whole.width) + v * 0), 0, accuracy: 1e-9)
      // Widening back to the whole picture restores it exactly.
      let back = cropped.cropped(to: .full)
      XCTAssertEqual(simd_distance(back.center, whole.center), 0, accuracy: 1e-9)
      XCTAssertEqual(back.width, whole.width, accuracy: 1e-9)
      XCTAssertTrue(back.crop.isFull)
      // And a crop of a crop is relative to the whole picture, not to the shown part.
      let again = cropped.cropped(to: CropRect(x0: 0, y0: 0, x1: 0.5, y1: 0.5))
      XCTAssertEqual(again.width, 100, accuracy: 1e-9)
      XCTAssertEqual(simd_distance(again.center, whole.cropped(to: CropRect(x0: 0, y0: 0, x1: 0.5, y1: 0.5)).center), 0, accuracy: 1e-9)
    }
  }

  func testACroppedPictureIsSelectedMovedAndHitAsTheRectangleItLooksLike() {
    let cropped = image().cropped(to: CropRect(x0: 0, y0: 0, x1: 0.5, y1: 1))
    XCTAssertEqual(cropped.bounds, Rect(x: 200, y: 250, width: 100, height: 100), "its bounds are the shown part's")
    XCTAssertTrue(cropped.contains(Vec2(210, 260)))
    XCTAssertFalse(cropped.contains(Vec2(350, 300)), "the cropped away half is not the picture's any more")
    let moved = cropped.transformed(by: .translation(Vec2(10, 20)))
    XCTAssertEqual(moved.crop, cropped.crop, "a move keeps the crop")
    XCTAssertEqual(moved.center, cropped.center + Vec2(10, 20))
    let scaled = cropped.transformed(by: .scale(2, about: cropped.center))
    XCTAssertEqual(scaled.width, 200, accuracy: 1e-9)
    XCTAssertEqual(scaled.height, 200, accuracy: 1e-9, "the shown part's aspect stays")
  }

  // MARK: Persistence

  func testACropSurvivesTheFileAndAFileWithoutOneLoadsWhole() throws {
    let document = Document(pageCount: 1)
    let strokes = StrokeStore()
    var counter: UInt64 = 0
    let images = ImageStore(makeID: { counter += 1; return counter })
    let page = document.pages[0].id
    let whole = ImageItem(id: images.makeImageID(), asset: asset(1), pixelWidth: 400, pixelHeight: 200, center: Vec2(200, 200), width: 160)
    let cropped = ImageItem(id: images.makeImageID(), asset: asset(2), pixelWidth: 400, pixelHeight: 200, center: Vec2(300, 300), width: 100).cropped(to: CropRect(x0: 0.1, y0: 0.2, x1: 0.6, y1: 0.9))
    images.append([whole, cropped], to: page)
    let data = NotebookArchive.encode(document: document, strokes: strokes, images: images)
    let back = try NotebookArchive.decode(data)
    let list = try XCTUnwrap(back.images[page])
    XCTAssertEqual(list.count, 2)
    XCTAssertTrue(list[0].crop.isFull, "an image without a crop loads whole")
    XCTAssertEqual(list[1], cropped, "the cropped one is exactly what was saved: crop, width and middle")
    XCTAssertEqual(list[1].aspect, cropped.aspect, accuracy: 1e-12)
    // Without any crop the file is what it was before the feature: no tag 3 (smaller by the crop block, and a reader before it loses nothing).
    let plain = NotebookArchive.encode(document: document, strokes: strokes, images: { let s = ImageStore(makeID: { 9 }); s.append([whole], to: page); return s }())
    XCTAssertEqual(try NotebookArchive.decode(plain).images[page]?.first?.crop, .full)
    XCTAssertLessThan(plain.count, data.count)
  }

  func testACopyCarriesTheCropAndAnOldClipIsWhole() throws {
    let cropped = image().cropped(to: CropRect(x0: 0.25, y0: 0, x1: 1, y1: 0.5))
    let back = try ImageClip.decode(ImageClip(images: [cropped]).encoded())
    XCTAssertEqual(back.images[0].crop, cropped.crop)
    XCTAssertEqual(back.images[0].width, cropped.width)
    // A version 1 clip (no crop fields) decodes whole.
    var w = ByteWriter()
    w.u8(1)
    w.varint(1)
    w.bytes(Data(asset().bytes))
    w.varint(400); w.varint(200)
    w.f64(10); w.f64(20); w.f64(100); w.f64(0)
    let old = try ImageClip.decode(w.data)
    XCTAssertTrue(old.images[0].crop.isFull)
    XCTAssertEqual(old.images[0].width, 100)
  }

  // MARK: The controller: crop, X, menu

  struct Rig {
    let layout: NotebookLayout
    let strokes: StrokeStore
    let images: ImageStore
    let commands: CommandStack
    let controller: SelectionController
    var first: PageFrame { layout.frames[0] }
  }

  func makeRig() -> Rig {
    let layout = NotebookLayout(document: Document(pageCount: 2))
    let strokes = StrokeStore()
    var counter: UInt64 = 100
    let images = ImageStore(makeID: { counter += 1; return counter })
    let content = NotebookContent(strokes: strokes, images: images)
    let commands = CommandStack(content: content)
    let controller = SelectionController(content: content, commands: commands, layout: { layout }, clipboard: MemoryClipboard())
    controller.schedule = { $0() }
    return Rig(layout: layout, strokes: strokes, images: images, commands: commands, controller: controller)
  }

  @discardableResult
  func add(_ rig: Rig, x: Double = 300, y: Double = 300) -> ImageItem {
    let item = ImageItem(id: rig.images.makeImageID(), asset: asset(), pixelWidth: 400, pixelHeight: 200, center: Vec2(x, y), width: 200)
    rig.images.append([item], to: rig.first.id)
    return item
  }

  func testCropIsOneUndoStepAndCancelAndAnUndoWhileCroppingChangeNothing() throws {
    let rig = makeRig()
    let item = add(rig)
    XCTAssertTrue(rig.controller.selectImage(at: Vec2(300, 300), reach: 2, on: rig.first))
    XCTAssertTrue(rig.controller.beginCrop())
    XCTAssertNotNil(rig.controller.state.cropSession)
    rig.controller.updateCrop(CropRect(x0: 0.25, y0: 0, x1: 0.75, y1: 1))
    XCTAssertEqual(rig.images.images(on: rig.first.id), [item], "nothing is committed while the window is dragged")
    XCTAssertTrue(rig.controller.commitCrop())
    XCTAssertNil(rig.controller.state.cropSession)
    let cropped = try XCTUnwrap(rig.images.images(on: rig.first.id).first)
    XCTAssertEqual(cropped.crop, CropRect(x0: 0.25, y0: 0, x1: 0.75, y1: 1))
    XCTAssertEqual(cropped.width, 100, accuracy: 1e-9)
    XCTAssertEqual(cropped.center.x, 300, accuracy: 1e-9)
    XCTAssertEqual(rig.commands.undoCount, 1)
    XCTAssertEqual(rig.commands.nextUndoName, "crop image")
    XCTAssertEqual(rig.controller.singlePicture, cropped, "the cropped picture is the selection")
    rig.commands.undo()
    XCTAssertEqual(rig.images.images(on: rig.first.id), [item], "one undo: whole again")
    rig.commands.redo()
    XCTAssertEqual(rig.images.images(on: rig.first.id).first?.crop, cropped.crop)
    // Reopen it and widen it again (the original bytes are the same file: only the rectangle changes).
    XCTAssertTrue(rig.controller.selectImage(at: Vec2(300, 300), reach: 2, on: rig.first))
    XCTAssertTrue(rig.controller.beginCrop())
    rig.controller.updateCrop(.full)
    XCTAssertTrue(rig.controller.commitCrop())
    XCTAssertEqual(rig.images.images(on: rig.first.id).first, item, "widened to the whole picture: exactly as inserted")
    // Cancel: nothing changes and the picture stays selected.
    let before = rig.commands.undoCount
    XCTAssertTrue(rig.controller.selectImage(at: Vec2(300, 300), reach: 2, on: rig.first))
    XCTAssertTrue(rig.controller.beginCrop())
    rig.controller.updateCrop(CropRect(x0: 0, y0: 0, x1: 0.3, y1: 0.3))
    rig.controller.cancelCrop()
    XCTAssertEqual(rig.commands.undoCount, before)
    XCTAssertEqual(rig.images.images(on: rig.first.id).first, item)
    XCTAssertNotNil(rig.controller.singlePicture)
    // An undo while cropping drops the crop (the two-finger double tap's undo).
    XCTAssertTrue(rig.controller.beginCrop())
    rig.controller.updateCrop(CropRect(x0: 0, y0: 0, x1: 0.3, y1: 0.3))
    rig.commands.undo()
    XCTAssertNil(rig.controller.state.cropSession)
  }

  func testCropIsOnlyForOnePictureAndTheXRemovesJustThatPictureAsDeleteImage() throws {
    let rig = makeRig()
    add(rig, x: 200, y: 200)
    add(rig, x: 400, y: 600)
    XCTAssertNil(rig.controller.singlePicture, "nothing selected")
    XCTAssertFalse(rig.controller.beginCrop())
    XCTAssertFalse(rig.controller.removeSelectedPicture())
    XCTAssertTrue(rig.controller.select(loop: [Vec2(0, 0), Vec2(700, 0), Vec2(700, 800), Vec2(0, 800)], on: rig.first))
    XCTAssertNil(rig.controller.singlePicture, "two pictures: no X, no Crop")
    XCTAssertEqual(SelectionMenuItem.items(for: .selection, singlePicture: rig.controller.singlePicture != nil).count, 6)
    XCTAssertTrue(rig.controller.selectImage(at: Vec2(400, 600), reach: 2, on: rig.first))
    XCTAssertNotNil(rig.controller.singlePicture)
    XCTAssertEqual(SelectionMenuItem.items(for: .selection, singlePicture: true).map { $0.title }, ["Cut", "Copy", "Delete", "Duplicate", "Share", "Deselect", "Crop"], "a picture: Share instead of Take Screenshot, Crop last")
    XCTAssertEqual(SelectionMenuItem.items(for: .selection).map { $0.title }, ["Cut", "Copy", "Delete", "Duplicate", "Take Screenshot", "Deselect"], "ink or a mixed selection: as before")
    XCTAssertTrue(rig.controller.removeSelectedPicture())
    XCTAssertEqual(rig.images.images(on: rig.first.id).count, 1)
    XCTAssertEqual(rig.commands.nextUndoName, "delete image")
    XCTAssertEqual(rig.commands.undoCount, 1)
    rig.commands.undo()
    XCTAssertEqual(rig.images.images(on: rig.first.id).count, 2)
  }

  func testALongHoldOnAPictureSelectsItAndBringsTheMenuAndLeavesItAloneIfItIsAlreadyUp() {
    let rig = makeRig()
    add(rig)
    XCTAssertTrue(rig.controller.selectPictureWithMenu(at: Vec2(300, 300), reach: 2, on: rig.first))
    XCTAssertTrue(rig.controller.state.menuVisible)
    XCTAssertNotNil(rig.controller.singlePicture)
    XCTAssertTrue(rig.controller.selectImage(at: Vec2(300, 300), reach: 2, on: rig.first), "the same picture again")
    XCTAssertTrue(rig.controller.state.menuVisible, "its selection is not rebuilt: the menu stays")
    XCTAssertFalse(rig.controller.selectPictureWithMenu(at: Vec2(600, 700), reach: 2, on: rig.first), "empty paper: nothing")
  }

  // MARK: The frame and the lasso

  func testTheFrameHasEightHandlesAndTheInsidePansAndTheLassoDragsThem() throws {
    let rig = makeRig()
    add(rig)
    let box = CameraBox(Camera(centre: Vec2(306, 440), zoom: 1.4, viewport: Vec2(834, 1194)))
    let environment = ToolEnvironment(
      store: rig.strokes, commands: rig.commands, configuration: PenConfigurationStore(defaults: UserDefaults(suiteName: "ink-crop-\(UUID().uuidString)")!),
      layout: { rig.layout }, camera: { _ in box.camera }, cursor: ToolCursor(), selection: rig.controller)
    let tool = try XCTUnwrap(ToolFactory.makeTools(environment).first { $0.identifier == .lasso } as? LassoTool)
    XCTAssertTrue(rig.controller.selectImage(at: Vec2(300, 300), reach: 2, on: rig.first))
    XCTAssertTrue(rig.controller.beginCrop())
    let session = try XCTUnwrap(rig.controller.state.cropSession)
    let geometry = CropGeometry(session: session, pageOrigin: rig.first.rect.origin)
    func view(_ p: Vec2) -> Vec2 { box.camera.viewPoint(fromNotebook: rig.first.rect.origin + p) }
    XCTAssertEqual(geometry.viewHandles(box.camera).count, 8)
    XCTAssertEqual(geometry.hit(view(Vec2(200, 250)), camera: box.camera), .corner(0))
    XCTAssertEqual(geometry.hit(view(Vec2(300, 250)), camera: box.camera), .edge(0))
    XCTAssertEqual(geometry.hit(view(Vec2(400, 300)), camera: box.camera), .edge(1))
    XCTAssertEqual(geometry.hit(view(Vec2(300, 300)), camera: box.camera), .body)
    XCTAssertNil(geometry.hit(view(Vec2(600, 700)), camera: box.camera))
    XCTAssertTrue(tool.claimsTouch(atView: view(Vec2(200, 250)), time: 5), "a finger on a handle is the crop's even in pencil-only mode")
    XCTAssertFalse(tool.claimsTouch(atView: view(Vec2(600, 700)), time: 5))
    // Drag the left edge in by a quarter of the width (50 units) with the Pencil.
    func sample(_ p: Vec2, _ t: TimeInterval) -> ViewSample { ViewSample(position: view(p), time: t) }
    tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(Vec2(200, 300), 10)]))
    for k in 1...10 { tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(Vec2(200 + 5 * Double(k), 300), 10 + Double(k) * 0.01)])) }
    tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(Vec2(250, 300), 10.2)]))
    XCTAssertEqual(session.working.x0, 0.25, accuracy: 1e-9)
    XCTAssertEqual(session.working.x1, 1, accuracy: 1e-9)
    XCTAssertEqual(rig.images.images(on: rig.first.id).first?.crop, .full, "still nothing committed")
    // A touch off every handle does nothing (it does not draw a loop or select).
    tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(Vec2(600, 700), 20)]))
    tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(Vec2(650, 700), 20.1)]))
    tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(Vec2(650, 700), 20.2)]))
    XCTAssertNotNil(rig.controller.state.cropSession)
    XCTAssertEqual(session.working.x0, 0.25, accuracy: 1e-9)
    // Pan the window by dragging inside: it moves, its size does not.
    tool.stylusBegan(StylusBatch(kind: .finger, samples: [sample(Vec2(320, 300), 30)]))
    tool.stylusMoved(StylusBatch(kind: .finger, samples: [sample(Vec2(300, 300), 30.1)]))
    tool.stylusEnded(StylusBatch(kind: .finger, samples: [sample(Vec2(300, 300), 30.2)]))
    XCTAssertEqual(session.working.width, 0.75, accuracy: 1e-9)
    XCTAssertEqual(session.working.x0, 0.15, accuracy: 1e-9, "20 units left of 200 across the whole picture is a tenth: 0.25 - 0.1")
    XCTAssertTrue(rig.controller.commitCrop())
    XCTAssertEqual(rig.commands.undoCount, 1, "all those drags are one step")
  }

  final class CameraBox { var camera: Camera
    init(_ c: Camera) { camera = c } }
}
