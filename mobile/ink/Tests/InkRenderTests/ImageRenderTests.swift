import XCTest
import Metal
import simd
import InkCore
@testable import InkRender

/// Images on the GPU, through the renderer the app uses (paper, then images, then ink): the picture against a CPU reference at several
/// zooms and turns, ink over an image, a lifted image drawn once and a hidden one not at all, the clip to the page, the placeholder, the
/// screenshot.
final class ImageRenderTests: XCTestCase {
  /// Compares every few units of the picture with the reference, leaving out pixels near an edge or a quadrant boundary (blends).
  func assertMatches(_ picture: ImageScene.Picture, _ scene: ImageScene, images: [ImageItem], margin: Double, step: Double = 3, tolerance: Int = 3, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    var checked = 0, wrong = 0
    var worst = ""
    var y = 12.0
    while y < 188 {
      var x = 12.0
      while x < 188 {
        let p = Vec2(x, y)
        let nearest = images.map { ImageScene.clearance(p, of: $0) }.max() ?? -100
        let ownMargin = images.isEmpty ? 100 : images.map { abs(ImageScene.clearance(p, of: $0)) }.min()!
        // Skip a point close to an edge or a boundary of any image; paper far from every image is checked too.
        if ownMargin > margin || (nearest < -margin) {
          let got = picture.rgb(at: p), want = scene.expected(p, images: images)
          checked += 1
          if abs(Int(got.0) - Int(want.0)) > tolerance || abs(Int(got.1) - Int(want.1)) > tolerance || abs(Int(got.2) - Int(want.2)) > tolerance {
            wrong += 1
            if worst.isEmpty { worst = "at (\(x), \(y)): got \(got), wanted \(want)" }
          }
        }
        x += step
      }
      y += step
    }
    XCTAssertGreaterThan(checked, 200, "\(message): enough points were compared", file: file, line: line)
    XCTAssertEqual(wrong, 0, "\(message): \(wrong) of \(checked) points differ, first \(worst)", file: file, line: line)
  }

  // MARK: The picture against the reference

  func testAnImageIsItsPatternAt_HalfOneAndFourPixelsAUnit() throws {
    let scene = try ImageScene()
    let image = scene.add()
    for ppu in [0.5, 1.0, 4.0] {
      assertMatches(try scene.render(ppu: ppu), scene, images: [image], margin: 7, "unturned at \(ppu) px a unit")
    }
  }

  func testATurnedImageIsItsPatternTurned() throws {
    let scene = try ImageScene()
    let image = scene.add(x: 100, y: 95, width: 110, angle: 0.7)
    for ppu in [0.5, 1.0, 4.0] {
      assertMatches(try scene.render(ppu: ppu), scene, images: [image], margin: 7, "turned 0.7 rad at \(ppu) px a unit")
    }
  }

  func testTheImageCoversItsAreaAndItsEdgeIsAntialiasedWithNoStairSteps() throws {
    let scene = try ImageScene()
    let image = scene.add(x: 100, y: 100, width: 100, angle: 0.5)
    let ppu = 4.0
    let picture = try scene.render(ppu: ppu)
    // Coverage: the sum over pixels of how far from paper they are, against the area, to within 1 %.
    var covered = 0.0
    for i in stride(from: 0, to: picture.bytes.count, by: 4) {
      let blue = Double(picture.bytes[i]), green = Double(picture.bytes[i + 1]), red = Double(picture.bytes[i + 2])
      // Every quadrant colour has a full channel at 255 and the paper is 43: the largest channel's rise over the paper is the coverage.
      covered += max(0, (max(red, green, blue) - 43) / (255 - 43))
    }
    XCTAssertEqual(covered / (ppu * ppu), image.width * image.height, accuracy: image.width * image.height * 0.01, "area in page units")
    // Antialiasing: along the edge of a turned image there are in-between pixels, not only the two colours.
    var between = 0
    for i in stride(from: 0, to: picture.bytes.count, by: 4) where picture.bytes[i + 2] > 60 && picture.bytes[i + 2] < 235 && picture.bytes[i + 1] < 50 && picture.bytes[i] < 120 { between += 1 }
    XCTAssertGreaterThan(between, 100, "edge pixels carry partial coverage")
  }

  func testNothingOutsideTheImageIsTouched() throws {
    let scene = try ImageScene()
    scene.add(x: 60, y: 60, width: 50)
    let picture = try scene.render(ppu: 2)
    for p in [Vec2(150, 150), Vec2(170, 40), Vec2(40, 170), Vec2(100, 120)] {
      let got = picture.rgb(at: p)
      XCTAssertEqual(Int(got.0), 43, accuracy: 1, "paper at \(p)")
      XCTAssertEqual(Int(got.1), 43, accuracy: 1)
      XCTAssertEqual(Int(got.2), 43, accuracy: 1)
    }
  }

  func testTheNewestImageIsOnTopOfTheOthers() throws {
    let scene = try ImageScene()
    let below = scene.add(x: 90, y: 100, width: 100)
    let above = scene.add(x: 120, y: 100, width: 100, asset: 2)
    assertMatches(try scene.render(ppu: 2), scene, images: [below, above], margin: 7, "two overlapping images")
  }

  // MARK: Ink over images

  func testInkOverAnImageCompositesOverItWhicheverWasAddedFirst() throws {
    for inkFirst in [true, false] {
      let scene = try ImageScene()
      let line = Stroke(id: scene.content.strokes.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(Vec2(40, 80), radius: 3), to: StrokeNode(Vec2(160, 80), radius: 3)))
      let image: ImageItem
      if inkFirst {
        scene.content.strokes.append(line, to: scene.page.id)
        image = scene.add()
      } else {
        image = scene.add()
        scene.content.strokes.append(line, to: scene.page.id)
      }
      let picture = try scene.render(ppu: 4)
      for x in [60.0, 80, 120, 150] {
        let ink = picture.rgb(at: Vec2(x, 80))
        XCTAssertGreaterThan(Int(ink.0), 250, "ink on the image at x = \(x) (ink added \(inkFirst ? "before" : "after") the image)")
        XCTAssertGreaterThan(Int(ink.1), 250)
        XCTAssertGreaterThan(Int(ink.2), 250)
      }
      let ink = picture.rgb(at: Vec2(45, 80))   // over the paper, left of the image (it starts at x = 50)
      XCTAssertGreaterThan(Int(ink.0), 250, "ink off the image too")
      let red = picture.rgb(at: Vec2(80, 90)), green = picture.rgb(at: Vec2(120, 90))   // under the line, over the image
      XCTAssertEqual(Int(red.0), 255, accuracy: 3)
      XCTAssertEqual(Int(red.1), 0, accuracy: 3)
      XCTAssertEqual(Int(green.1), 255, accuracy: 3)
      XCTAssertEqual(Int(green.0), 0, accuracy: 3)
      _ = image
    }
  }

  func testTranslucentInkShowsTheImageThroughIt() throws {
    let scene = try ImageScene()
    scene.add()
    let line = Stroke(id: scene.content.strokes.makeStrokeID(), color: InkColor(r: 255, g: 255, b: 255, a: 128), nodes: StrokeChain.line(from: StrokeNode(Vec2(60, 80), radius: 4), to: StrokeNode(Vec2(90, 80), radius: 4)))
    scene.content.strokes.append(line, to: scene.page.id)
    let through = try scene.render(ppu: 4).rgb(at: Vec2(75, 80))
    // Half white over red: red stays strong, green and blue come up to about half.
    XCTAssertEqual(Int(through.0), 255, accuracy: 4)
    XCTAssertEqual(Int(through.1), 128, accuracy: 6)
    XCTAssertEqual(Int(through.2), 128, accuracy: 6)
  }

  // MARK: Lifted and hidden

  private func select(_ scene: ImageScene, _ items: [ImageItem]) -> SelectionState {
    let state = SelectionState()
    scene.renderer.selection = state
    state.select(Selection(page: scene.page.id, sets: [ImageSet(page: scene.page.id, images: items)]))
    return state
  }

  func testALiftedImageWithTheIdentityIsThePageOwnPicture() throws {
    let scene = try ImageScene()
    let image = scene.add(angle: 0.3)
    let before = try scene.render(ppu: 2)
    let state = select(scene, [image])
    XCTAssertEqual(scene.renderer.liftedLayers.map { $0.kind.rawValue }, ["images", "strokes"])
    state.lift()
    state.move(to: .identity, target: scene.page.id, offset: .zero)
    let lifted = try scene.render(ppu: 2)
    var worst = 0
    for (a, b) in zip(before.bytes, lifted.bytes) { worst = max(worst, abs(Int(a) - Int(b))) }
    XCTAssertLessThanOrEqual(worst, 1, "lifting changes no pixel")
  }

  func testALiftedImageIsDrawnOnceWithTheTransformAndItsOldPlaceIsEmpty() throws {
    let scene = try ImageScene()
    let image = scene.add(x: 80, y: 100, width: 80, angle: 0.2)
    let state = select(scene, [image])
    state.lift()
    let t = Similarity2D.about(Vec2(80, 100), scale: 1.25, angle: 0.3).then(.translation(Vec2(40, -10)))
    state.move(to: t, target: scene.page.id, offset: .zero)
    let picture = try scene.render(ppu: 2)
    let moved = image.transformed(by: t)
    assertMatches(picture, scene, images: [moved], margin: 7, "the lifted image equals the image moved on the CPU")
    // And once: where the image used to be and the moved one is not, nothing is left behind.
    let old = Vec2(45, 105)
    XCTAssertFalse(moved.contains(old, slack: 3))
    XCTAssertEqual(Int(picture.rgb(at: old).0), 43, accuracy: 1)
  }

  func testAHiddenImageDrawsNothingInThePageWhenTheLiftedOneIsOffThePage() throws {
    let scene = try ImageScene()
    let image = scene.add()
    let state = select(scene, [image])
    state.lift()
    state.move(to: .translation(Vec2(5000, 0)), target: scene.page.id, offset: .zero)
    assertMatches(try scene.render(ppu: 2), scene, images: [], margin: 0, "the page without its lifted image")
  }

  func testALiftedImageStaysUnderTheInkAndTheInkIsNotLifted() throws {
    let scene = try ImageScene()
    let image = scene.add()
    let line = Stroke(id: scene.content.strokes.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(Vec2(30, 80), radius: 3), to: StrokeNode(Vec2(170, 80), radius: 3)))
    scene.content.strokes.append(line, to: scene.page.id)
    let state = select(scene, [image])
    state.lift()
    state.move(to: .translation(Vec2(0, -8)), target: scene.page.id, offset: .zero)
    let picture = try scene.render(ppu: 4)
    XCTAssertGreaterThan(Int(picture.rgb(at: Vec2(100, 80)).1), 250, "the unselected ink is over the lifted image")
    XCTAssertGreaterThan(Int(picture.rgb(at: Vec2(40, 80)).0), 250, "and where it was drawn, it is still there")
  }

  func testAMixedLiftedSelectionMovesBothKindsWithOneTransform() throws {
    let scene = try ImageScene()
    let image = scene.add(x: 90, y: 110, width: 90)
    let line = Stroke(id: scene.content.strokes.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(Vec2(60, 90), radius: 3), to: StrokeNode(Vec2(120, 90), radius: 3)))
    scene.content.strokes.append(line, to: scene.page.id)
    let state = SelectionState()
    scene.renderer.selection = state
    state.select(Selection(page: scene.page.id, sets: [ImageSet(page: scene.page.id, images: [image]), StrokeSet(page: scene.page.id, strokes: [line])]))
    scene.renderer.prepareSelectionLayer()
    XCTAssertEqual(scene.renderer.selectionLayerBuilds, 2, "one build for the strokes' layer and one for the images'")
    state.lift()
    state.move(to: .translation(Vec2(30, 20)), target: scene.page.id, offset: .zero)
    let picture = try scene.render(ppu: 4)
    XCTAssertGreaterThan(Int(picture.rgb(at: Vec2(105, 110)).0), 250, "the ink moved with the image: it is at y = 110 now")
    let onImage = picture.rgb(at: Vec2(100, 125))
    XCTAssertEqual(Int(onImage.0), 255, accuracy: 4, "the image moved too: its red quadrant is under (100, 125) now")
    XCTAssertEqual(Int(onImage.1), 0, accuracy: 4)
    XCTAssertEqual(Int(picture.rgb(at: Vec2(70, 90)).0), 43, accuracy: 3, "where the ink was: bare paper (the image was lower and is not there)")
  }

  // MARK: Clip, placeholder, screenshot

  func testAnImageHangingOffItsPageIsClippedToIt() throws {
    let scene = try ImageScene(pageCount: 2)
    // On the second page, reaching 40 units above its top edge: the gap is 20, so unclipped it would be drawn over the first page's last
    // 20 units (the second page's layers come after the first's). Drawn at half a pixel a unit so the camera sees both pages.
    scene.add(x: 100, y: -15, width: 100, on: scene.pages[1])
    let picture = try scene.render(ppu: 0.5, rect: Rect(x: 20, y: 170, width: 160, height: 28), of: scene.pages[0])
    for p in [Vec2(60, 185), Vec2(100, 190), Vec2(140, 194)] {
      XCTAssertEqual(Int(picture.rgb(at: p).0), 43, accuracy: 1, "the first page is bare at \(p)")
    }
    // And on its own page it is there: the second page's top rows show the picture.
    let own = try scene.render(ppu: 2, rect: Rect(x: 20, y: 2, width: 160, height: 20), of: scene.pages[1])
    XCTAssertNotEqual(Int(own.rgb(at: Vec2(80, 6)).0), 43, "the part inside the page is drawn")
  }

  func testAnImageWhoseTextureIsNotReadyIsAPlaceholderThatTurnsIntoThePicture() throws {
    let pixels = PatternPixelSource()
    let gate = DispatchSemaphore(value: 0)
    pixels.gate = gate
    let scene = try ImageScene(pixels: pixels, synchronous: false)
    let image = scene.add()
    let arrived = expectation(description: "texture ready")
    arrived.assertForOverFulfill = false
    scene.renderer.onContentReady = { arrived.fulfill() }
    let first = try scene.render(ppu: 2)
    // The picture's footprint is there at once, in the placeholder colour: no blank paper where it will be.
    let held = first.rgb(at: Vec2(80, 80))
    XCTAssertEqual(Int(held.0), 69, accuracy: 3)
    XCTAssertEqual(Int(held.2), 74, accuracy: 3)
    XCTAssertEqual(Int(first.rgb(at: Vec2(30, 30)).0), 43, accuracy: 1, "and only there")
    gate.signal()
    gate.signal()
    wait(for: [arrived], timeout: 10)
    assertMatches(try scene.render(ppu: 2), scene, images: [image], margin: 7, "once the texture arrived")
  }

  func testAFailedDecodeStaysAPlaceholderAndIsCounted() throws {
    let pixels = PatternPixelSource()
    let scene = try ImageScene(pixels: pixels)
    pixels.failing = [scene.asset(1)]
    scene.add()
    let picture = try scene.render(ppu: 2)
    XCTAssertEqual(Int(picture.rgb(at: Vec2(80, 80)).0), 69, accuracy: 3)
    XCTAssertEqual(scene.renderer.imageResources?.textureStatistics.failures, 1)
    _ = try scene.render(ppu: 2)
    XCTAssertEqual(scene.renderer.imageResources?.textureStatistics.failures, 1, "not asked again every frame")
  }

  func testTheScreenshotOfARegionIncludesTheImagesAndEncodesToAPNG() throws {
    let scene = try ImageScene()
    let image = scene.add(angle: -0.4)
    let region = Rect(x: 20, y: 30, width: 160, height: 140)
    let rendered = try XCTUnwrap(scene.renderer.renderRegion(scene: scene.scene, page: scene.page.id, rect: region, pixelsPerUnit: 3))
    XCTAssertEqual(rendered.width, 480)
    XCTAssertEqual(rendered.height, 420)
    let picture = ImageScene.Picture(width: rendered.width, height: rendered.height, bytes: rendered.bytes, origin: region.origin, pixelsPerUnit: 3)
    let centreLeft = image.center + Vec2(-20, -8)
    XCTAssertEqual(picture.rgb(at: centreLeft).0, scene.expected(centreLeft, images: [image]).0, "the picture is in the screenshot")
    let png = try XCTUnwrap(PNGEncoder.encode(rendered))
    XCTAssertEqual(PNGEncoder.size(ofPNG: png)?.width, 480)
  }

  func testCopyIsASubmittedPictureThatFinishesOnAnotherThread() throws {
    let scene = try ImageScene()
    let image = scene.add()
    let pending = try XCTUnwrap(scene.renderer.submitRegion(scene: scene.scene, page: scene.page.id, rect: Rect(x: 40, y: 60, width: 120, height: 80), pixelsPerUnit: 2))
    XCTAssertEqual(pending.width, 240)
    let done = expectation(description: "finished off the main thread")
    var rendered: NotebookRenderer.RenderedImage?
    DispatchQueue.global().async {
      XCTAssertFalse(Thread.isMainThread)
      rendered = pending.finish()
      done.fulfill()
    }
    wait(for: [done], timeout: 10)
    let made = try XCTUnwrap(rendered)
    let picture = ImageScene.Picture(width: made.width, height: made.height, bytes: made.bytes, origin: Vec2(40, 60), pixelsPerUnit: 2)
    let p = image.center + Vec2(-20, -8)
    XCTAssertEqual(picture.rgb(at: p).0, scene.expected(p, images: [image]).0)
  }
}

/// Ink over pictures with BOTH shader variants: the exact union through framebuffer fetch (every GPU of a device and of an Apple-silicon Mac) and
/// the per-segment composite (the simulator). The owner saw pictures above the ink on the iPad, where the first one runs and the simulator does not.
final class InkOverPictureVariantsTests: XCTestCase {
  /// A stroke from (40, 100) to (160, 100) with a loop back over itself, so that its segments overlap (the union has work to do), white at `alpha`.
  func stroke(_ scene: ImageScene, alpha: UInt8, y: Double = 100) -> Stroke {
    var nodes = StrokeChain.line(from: StrokeNode(Vec2(40, y), radius: 4), to: StrokeNode(Vec2(160, y), radius: 4))
    nodes += StrokeChain.line(from: StrokeNode(Vec2(160, y), radius: 4), to: StrokeNode(Vec2(80, y), radius: 4))
    return Stroke(id: scene.content.strokes.makeStrokeID(), color: InkColor(r: 255, g: 255, b: 255, a: alpha), nodes: nodes)
  }

  func variants() -> [Bool] { [true, false] }

  /// Opaque ink over a picture is the ink's colour, exactly as it is over paper, whichever variant draws it.
  func testOpaqueInkIsOverThePictureInBothVariants() throws {
    for fetch in variants() {
      let scene = try ImageScene(unionFetch: fetch)
      scene.content.strokes.append(stroke(scene, alpha: 255), to: scene.page.id)
      scene.add()    // the picture is inserted AFTER the ink was written: it must still be under it
      let picture = try scene.render(ppu: 4)
      for x in [60.0, 90, 120, 150] {
        let c = picture.rgb(at: Vec2(x, 100))
        XCTAssertGreaterThan(Int(c.0), 250, "union fetch \(fetch): ink over the picture at x = \(x)")
        XCTAssertGreaterThan(Int(c.1), 250)
        XCTAssertGreaterThan(Int(c.2), 250)
      }
      let off = picture.rgb(at: Vec2(45, 100))
      XCTAssertGreaterThan(Int(off.0), 250, "and over paper")
    }
  }

  /// Translucent ink over a picture shows the picture through it by the ink's own opacity, the same share as over paper. With the exact union
  /// (framebuffer fetch) that holds once even where the stroke overlaps itself; the per-segment variant (the simulator) over-blends overlaps by
  /// design, so it is held to a stroke that does not overlap itself.
  func testTranslucentInkOverAPictureIsTheInkOverThePictureOnceInBothVariants() throws {
    let a = 128.0 / 255
    for fetch in variants() {
      let scene = try ImageScene(unionFetch: fetch)
      scene.add()
      let single = Stroke(id: scene.content.strokes.makeStrokeID(), color: InkColor(r: 255, g: 255, b: 255, a: 128), nodes: StrokeChain.line(from: StrokeNode(Vec2(40, 100), radius: 4), to: StrokeNode(Vec2(160, 100), radius: 4)))
      scene.content.strokes.append(fetch ? stroke(scene, alpha: 128) : single, to: scene.page.id)
      let picture = try scene.render(ppu: 4)
      // Over the red quadrant (x 50...100, y 75...100) and the green one (x 100...150, y 75...100), just above the line's middle.
      for (p, under) in [(Vec2(70, 98), (255.0, 0.0, 0.0)), (Vec2(130, 98), (0.0, 255.0, 0.0))] {
        let got = picture.rgb(at: p)
        let want = (255 * a + under.0 * (1 - a), 255 * a + under.1 * (1 - a), 255 * a + under.2 * (1 - a))
        XCTAssertEqual(Double(got.0), want.0, accuracy: 6, "union fetch \(fetch) at \(p): red")
        XCTAssertEqual(Double(got.1), want.1, accuracy: 6)
        XCTAssertEqual(Double(got.2), want.2, accuracy: 6)
      }
      // Off the picture: the same ink over the paper.
      let paper = picture.rgb(at: Vec2(45, 100))
      let wantPaper = 255 * a + Double(ImageScene.paper) * (1 - a)
      XCTAssertEqual(Double(paper.0), wantPaper, accuracy: 6, "union fetch \(fetch): over paper")
    }
  }

  /// A stroke that starts on the picture and leaves it (the owner: "a new stroke only shows where it leaves the picture") is as visible on
  /// the picture as off it.
  func testAStrokeLeavingThePictureIsAsVisibleOnItAsOffIt() throws {
    for fetch in variants() {
      let scene = try ImageScene(unionFetch: fetch)
      scene.add()    // 50...150 x 75...125
      let line = Stroke(id: scene.content.strokes.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(Vec2(100, 100), radius: 4), to: StrokeNode(Vec2(180, 100), radius: 4)))
      scene.content.strokes.append(line, to: scene.page.id)
      let picture = try scene.render(ppu: 4)
      for x in [110.0, 130, 145, 165] {
        let c = picture.rgb(at: Vec2(x, 100))
        XCTAssertGreaterThan(Int(c.0), 250, "union fetch \(fetch): white ink at x = \(x) (the picture ends at 150)")
        XCTAssertGreaterThan(Int(c.2), 250)
      }
    }
  }

  /// The fetch variant is really the one that runs on this Mac (so the test above is not two runs of the same shader).
  func testThisMacRunsTheFetchVariantAndTheSimulatorsIsAvailableToo() throws {
    let fetching = try ImageScene(unionFetch: true)
    XCTAssertTrue(fetching.context.exactUnion)
    let plain = try ImageScene(unionFetch: false)
    XCTAssertFalse(plain.context.exactUnion)
  }
}
