import XCTest
import Metal
import ImageIO
@testable import InkCore
@testable import InkAsk
@testable import InkRender

/// Every op of the ask contract, and the whole stroke font, drawn by the engine's own renderer (the answer's strokes are kept into a notebook,
/// written to its package, read back and rendered like a cover) into PNGs under $ORCA_ARTIFACTS to be looked at, with a check that each
/// example put ink where it belongs.
final class AskContactSheetTests: XCTestCase {
  private final class Pages: AskPageDirectory {
    var pages: [AskPageInfo]
    var askedPage = 1
    init(_ pages: [AskPageInfo]) { self.pages = pages }
    func page(number: Int) -> AskPageInfo? { pages.indices.contains(number - 1) ? pages[number - 1] : nil }
  }

  private struct Cell {
    var rect: Rect
    var label: String
    var ops: [String]
  }

  private var directory: URL!
  private var output: URL!

  override func setUpWithError() throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device on this machine") }
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ink-ask-\(UUID().uuidString).inkbook")
    let artifacts = ProcessInfo.processInfo.environment["ORCA_ARTIFACTS"]
    output = URL(fileURLWithPath: artifacts ?? FileManager.default.temporaryDirectory.appendingPathComponent("ink-ask-sheets").path)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

  private func op(_ json: String) -> AskOp { try! JSONDecoder().decode(AskOp.self, from: Data(json.utf8)) }

  private func label(_ text: String, _ x: Double, _ y: Double) -> String {
    #"{"k":"text","x":\#(x),"y":\#(y),"size":9,"text":"\#(text)","color":"777777","width":0.6}"#
  }

  /// Draws `pagesOps[i]` on page i+1 of a notebook of light pages, keeps it, saves it and renders each page at `width` pixels.
  private func render(_ name: String, pages pagesOps: [[String]], width: Int = 1224) throws -> [(png: Data, image: (width: Int, height: Int, pixel: (Int, Int) -> (r: Int, g: Int, b: Int)))] {
    let pages = pagesOps.map { _ in Page(background: .template(.blankLight)) }
    let directory = self.directory.appendingPathComponent(name)
    let opened = try NotebookStorage.open(at: directory, makePages: { pages })
    let directoryOfPages = Pages(pages.map { AskPageInfo(id: $0.id, size: $0.size) })
    let draft = DraftDrawing(pages: directoryOfPages, style: InkStyle(colorHex: 0x1A1A1A, penWidth: 1.6, highlightHex: 0xFFD60A))
    var index = 0
    for (pageIndex, ops) in pagesOps.enumerated() {
      for json in ops {
        index += 1
        var withPage = json
        withPage.insert(contentsOf: #""page":\#(pageIndex + 1),"#, at: withPage.index(after: withPage.startIndex))
        let result = draft.applyDraw(id: "o\(index)", op: op(withPage))
        XCTAssertTrue(result.ok, "\(name): \(json.prefix(80)) -> \(result.error ?? "")")
      }
    }
    let store = StrokeStore()
    let stack = CommandStack(store: store)
    let command = try XCTUnwrap(draft.keep(into: store))
    stack.perform(command)
    var strokes: [PageID: [Stroke]] = [:]
    for page in pages { strokes[page.id] = store.strokes(on: page.id)?.strokes ?? [] }
    try opened.storage.write(pages: pages, strokes: strokes)
    let renderer = try PagePreviewRenderer()
    var out: [(Data, (width: Int, height: Int, pixel: (Int, Int) -> (r: Int, g: Int, b: Int)))] = []
    for (i, _) in pages.enumerated() {
      let png = try XCTUnwrap(renderer.previewPNG(notebook: directory, pageIndex: i, width: width))
      try png.write(to: output.appendingPathComponent("ask-\(name)-\(i + 1).png"))
      out.append((png, try decode(png)))
    }
    return out
  }

  private func decode(_ png: Data) throws -> (width: Int, height: Int, pixel: (Int, Int) -> (r: Int, g: Int, b: Int)) {
    let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let width = image.width, height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let context = try XCTUnwrap(CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return (width, height, { x, y in let i = (y * width + x) * 4; return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2])) })
  }

  /// How many pixels of the cell (page units) are not paper.
  private func ink(in rect: Rect, of image: (width: Int, height: Int, pixel: (Int, Int) -> (r: Int, g: Int, b: Int)), pageWidth: Double = 612) -> Int {
    let scale = Double(image.width) / pageWidth
    var count = 0
    for y in Int(rect.minY * scale)..<min(Int(rect.maxY * scale), image.height) {
      for x in Int(rect.minX * scale)..<min(Int(rect.maxX * scale), image.width) {
        let p = image.pixel(x, y)
        if p.r < 235 || p.g < 235 || p.b < 235 { count += 1 }
      }
    }
    return count
  }

  // MARK: The ops

  func testEveryOpThroughTheRealRenderer() throws {
    let cells: [Cell] = [
      Cell(rect: Rect(x: 20, y: 20, width: 270, height: 60), label: "stroke (pressure)", ops: [#"{"k":"stroke","points":[[30,60,0.2],[55,35,0.6],[80,62,1],[105,33,0.7],[130,60,0.3],[160,40,0.5],[200,58,0.9],[250,38,0.2]]}"#]),
      Cell(rect: Rect(x: 320, y: 20, width: 270, height: 60), label: "line", ops: [#"{"k":"line","from":[330,60],"to":[580,35]}"#, #"{"k":"line","from":[330,72],"to":[580,72],"width":4,"color":"D62828"}"#]),
      Cell(rect: Rect(x: 20, y: 100, width: 270, height: 80), label: "arrow", ops: [#"{"k":"arrow","from":[30,170],"to":[140,115]}"#, #"{"k":"arrow","from":[160,145],"to":[280,145],"color":"2A9D8F","width":3}"#, #"{"k":"arrow","from":[200,170],"to":[215,172]}"#]),
      Cell(rect: Rect(x: 320, y: 100, width: 270, height: 80), label: "rect", ops: [#"{"k":"rect","x":335,"y":115,"w":120,"h":55}"#, #"{"k":"rect","x":480,"y":125,"w":90,"h":40,"color":"6A4C93","width":3}"#]),
      Cell(rect: Rect(x: 20, y: 200, width: 270, height: 90), label: "ellipse", ops: [#"{"k":"ellipse","x":35,"y":215,"w":130,"h":65}"#, #"{"k":"ellipse","x":190,"y":215,"w":60,"h":60,"color":"E76F51","width":2.5}"#]),
      Cell(rect: Rect(x: 320, y: 200, width: 270, height: 90), label: "curve (smooth)", ops: [#"{"k":"curve","points":[[335,270],[380,215],[430,275],[480,220],[560,265]]}"#]),
      Cell(rect: Rect(x: 20, y: 310, width: 270, height: 60), label: "highlight (35 %)", ops: [#"{"k":"text","x":32,"y":325,"size":22,"text":"highlight me"}"#, #"{"k":"highlight","x":28,"y":320,"w":150,"h":32}"#, #"{"k":"highlight","x":150,"y":336,"w":120,"h":24,"color":"8AC926"}"#]),
      Cell(rect: Rect(x: 320, y: 310, width: 270, height: 60), label: "text, wrapped at maxWidth 220", ops: [#"{"k":"text","x":332,"y":324,"size":14,"text":"The quick brown fox jumps over the lazy dog","maxWidth":220}"#]),
      Cell(rect: Rect(x: 20, y: 390, width: 270, height: 150), label: "graph sin, cos/2", ops: [#"{"k":"graph","x":40,"y":405,"w":230,"h":120,"xRange":[-6.3,6.3],"yRange":[-1.5,1.5],"fns":["sin(x)","cos(x)/2"]}"#]),
      Cell(rect: Rect(x: 320, y: 390, width: 270, height: 150), label: "graph tan (asymptotes)", ops: [#"{"k":"graph","x":340,"y":405,"w":230,"h":120,"xRange":[-4.7,4.7],"yRange":[-4,4],"fns":["tan(x)"]}"#]),
      Cell(rect: Rect(x: 20, y: 560, width: 270, height: 150), label: "graph 1/x and sqrt(x)", ops: [#"{"k":"graph","x":40,"y":575,"w":230,"h":120,"xRange":[-4,4],"yRange":[-3,3],"fns":["1/x","sqrt(x)"]}"#]),
      Cell(rect: Rect(x: 320, y: 560, width: 270, height: 150), label: "graph x^2 - 2, 2^x (frame clips)", ops: [#"{"k":"graph","x":340,"y":575,"w":230,"h":120,"xRange":[-3,3],"yRange":[-3,6],"fns":["x^2-2","2^x"]}"#]),
      Cell(rect: Rect(x: 20, y: 725, width: 570, height: 50), label: "text sizes 12 / 16 / 20 / 26", ops: [#"{"k":"text","x":30,"y":738,"size":12,"text":"twelve"}"#, #"{"k":"text","x":105,"y":738,"size":16,"text":"sixteen"}"#, #"{"k":"text","x":195,"y":738,"size":20,"text":"twenty"}"#, #"{"k":"text","x":290,"y":738,"size":26,"text":"twenty-six"}"#]),
    ]
    var ops: [String] = []
    for cell in cells {
      ops.append(label(cell.label, cell.rect.minX, cell.rect.minY - 1))
      ops += cell.ops
    }
    let flow = [
      #"{"k":"text","x":306,"y":30,"size":26,"text":"How does a flowchart look?","align":"center"}"#,
      #"{"k":"rect","x":226,"y":90,"w":160,"h":56,"text":"start: read the question"}"#,
      #"{"k":"arrow","from":[306,146],"to":[306,190]}"#,
      #"{"k":"diamond","x":206,"y":190,"w":200,"h":110,"text":"is it a graph?"}"#,
      #"{"k":"arrow","from":[406,245],"to":[470,245]}"#, #"{"k":"text","x":412,"y":222,"size":14,"text":"yes"}"#,
      #"{"k":"arrow","from":[306,300],"to":[306,350]}"#, #"{"k":"text","x":314,"y":315,"size":14,"text":"no"}"#,
      #"{"k":"ellipse","x":470,"y":215,"w":120,"h":60,"text":"draw axes","color":"2A9D8F"}"#,
      #"{"k":"rect","x":206,"y":350,"w":200,"h":64,"text":"write the answer in words, then wrap it in a box so it stays tidy and short","size":18,"color":"6A4C93"}"#,
      #"{"k":"ellipse","x":40,"y":100,"w":110,"h":110,"text":"F","size":60,"color":"D62828"}"#,
      #"{"k":"rect","x":40,"y":440,"w":90,"h":30,"text":"tiny box text that is far too long","size":30}"#,
      #"{"k":"diamond","x":160,"y":430,"w":90,"h":60,"text":"?"}"#,
      #"{"k":"ellipse","x":280,"y":430,"w":60,"h":30,"text":"no room for this text"}"#,
    ]
    let pages = try render("ops", pages: [ops, flow])
    for cell in cells {
      let inside = Rect(x: cell.rect.minX, y: cell.rect.minY + 8, width: cell.rect.width, height: cell.rect.height - 8)
      XCTAssertGreaterThan(ink(in: inside, of: pages[0].image), 150, "\(cell.label) left no ink in its cell")
    }
  }

  // MARK: The font

  func testTheWholeFontAndNormalWriting() throws {
    let rows = [
      "ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz", "0123456789 !\\\"#$%&'()*+,-./:;<=>?@", "[\\\\]^_`{|}~ ΑΒΓΔΕΖΗΘΙΚΛΜΝΞΟΠΡΣΤΥΦΧΨΩ", "αβγδεζηθικλμνξοπρστυφχψω",
      "± × ÷ ≤ ≥ ≠ ≈ ≡ ∞ √ ∫ ∑ ∏ ∂ ∇ π θ → ← ↑ ↓ ° ∝ ∈", "∩ ∪ ⊂ ⊃ ∴ ∠ ⊥ ∃ ∓ · ⇒ − ‖ ½ ¼ ¾ € £ ¥ ß", "x² x³ x¹ ⁰⁴⁵⁶⁷⁸⁹ xⁿ⁺¹ x⁻² a₀ a₁ a₂ H₂O ₃₄₅₆₇₈₉ é ü ñ ç “quoted” – — …",
    ]
    var ops: [String] = []
    for (i, row) in rows.enumerated() {
      ops.append(#"{"k":"text","x":20,"y":\#(20 + i * 36),"size":24,"text":"\#(row)","maxWidth":590}"#)
    }
    for (i, size) in [12, 14, 16, 18, 20, 24, 30].enumerated() {
      ops.append(#"{"k":"text","x":20,"y":\#(320 + i * 44),"size":\#(size),"text":"size \#(size): The quick brown fox, F = ma, ∫ sin x dx = −cos x + C, π ≈ 3.14 ≤ θ","maxWidth":590}"#)
    }
    let writing = [
      #"{"k":"text","x":30,"y":40,"size":24,"text":"Newton's second law"}"#,
      #"{"k":"text","x":30,"y":76,"size":20,"text":"F = ma,  so a = F/m\nif m doubles, a halves (m ≠ 0)\nwork W = F·d·cos θ, θ = 30° → cos θ ≈ 0.87\nkinetic energy ½mv² ≥ 0, x² + y² = r²"}"#,
      #"{"k":"rect","x":24,"y":72,"w":160,"h":30,"color":"D62828"}"#,
      #"{"k":"arrow","from":[330,90],"to":[190,88],"color":"D62828"}"#,
      #"{"k":"text","x":335,"y":78,"size":16,"text":"this is the one","color":"D62828"}"#,
      #"{"k":"highlight","x":30,"y":104,"w":230,"h":26}"#,
      #"{"k":"text","x":30,"y":210,"size":18,"text":"A short explanation in normal writing size: the acceleration of an object is directly proportional to the net force on it and inversely proportional to its mass. Units: N = kg·m/s²."}"#,
      #"{"k":"graph","x":40,"y":330,"w":240,"h":150,"xRange":[0,10],"yRange":[0,10],"fns":["x","x^2/10"]}"#,
      #"{"k":"text","x":300,"y":340,"size":16,"text":"a = F/m is a line through the origin; a = x²/10 bends up"}"#,
    ]
    let pages = try render("font", pages: [ops, writing])
    XCTAssertGreaterThan(ink(in: Rect(x: 0, y: 0, width: 612, height: 260), of: pages[0].image), 5000)
    XCTAssertGreaterThan(ink(in: Rect(x: 0, y: 310, width: 612, height: 300), of: pages[0].image), 4000)
    XCTAssertGreaterThan(ink(in: Rect(x: 0, y: 20, width: 612, height: 500), of: pages[1].image), 4000)
  }
}
