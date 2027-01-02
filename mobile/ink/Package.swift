// swift-tools-version:5.9
import PackageDescription

// InkEngine: the handwriting engine behind the ravenink app (mobile/ink).
// One-way dependencies: InkCore <- InkRender <- InkUI <- the app.
//   InkCore   pure Swift (Foundation + simd): model, layout, camera, movement. `swift test` runs it on the Mac.
//   InkRender Metal: shaders, page-layer renderers, the notebook renderer.
//   InkLibrary  pure Swift (Foundation): the notebook library (an index and one package per notebook), the open tabs, the settings, covers and the
//             sync with the server (a client of the ink notebooks API). Knows InkCore only; `swift test` runs it on the Mac.
//   InkImport pure Swift + CoreGraphics (+ PencilKit where it exists): the importer of ravenh's notebooks (read from the server's /api/hnotes, never written to).
//   InkAsk    pure Swift (Foundation): "ask" (docs/orca-draw-contract.md): the client of the owner's orca (a streamed answer drawn as ink), the interpreter of its drawing ops,
//             the draft drawing held apart from the notebook until kept. Knows InkCore only; anything that needs InkRender sits behind a protocol.
//   InkUI     UIKit: the Metal-backed view, touch recognizer, display link, HUD. (Compiled only where UIKit exists.)
// The engine is optimised in Debug builds too: the owner installs Debug builds (they carry the
// sample-content menu and the HUD), and unoptimised Swift builds a 3 000-stroke page's GPU
// instances in 2.5 ms instead of 0.14 ms (M-series Mac; about three times that on an A12X), which
// is a dropped frame at 120 Hz whenever a page first scrolls into view. Breakpoints in the
// engine still work; local variables may read as optimised out.
let optimised: [SwiftSetting] = [.unsafeFlags(["-O"], .when(configuration: .debug))]

let package = Package(
  name: "InkEngine",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [
    .library(name: "InkCore", targets: ["InkCore"]),
    .library(name: "InkRender", targets: ["InkRender"]),
    .library(name: "InkUI", targets: ["InkUI"]),
    .library(name: "InkLibrary", targets: ["InkLibrary"]),
    .library(name: "InkImport", targets: ["InkImport"]),
    .library(name: "InkAsk", targets: ["InkAsk"]),
    // The Goodnotes import: the decoder (pure Swift + Compression, no ink engine) and the converter to a ravenink package.
    .library(name: "GoodnotesDecoder", targets: ["GoodnotesDecoder"]),
    .library(name: "GoodnotesImport", targets: ["GoodnotesImport"]),
  ],
  targets: [
    .target(name: "InkCore", swiftSettings: optimised),
    .target(name: "InkRender", dependencies: ["InkCore"], swiftSettings: optimised),
    .target(name: "InkUI", dependencies: ["InkCore", "InkRender", "InkAsk"], swiftSettings: optimised),
    .target(name: "InkLibrary", dependencies: ["InkCore"], swiftSettings: optimised),
    // The importer of ravenh's notebooks (PencilKit drawings read from the server's /api/hnotes, read only) into ravenink notebooks.
    .target(name: "InkImport", dependencies: ["InkCore", "InkLibrary", "InkRender"], swiftSettings: optimised),
    .target(name: "InkAsk", dependencies: ["InkCore"], swiftSettings: optimised),
    .target(name: "GoodnotesDecoder", swiftSettings: optimised),
    .target(name: "GoodnotesImport", dependencies: ["GoodnotesDecoder", "InkCore", "InkLibrary"], swiftSettings: optimised),
    // Builds small synthetic .goodnotes files for the tests (never shipped in a product; no owner content in it).
    .target(name: "GoodnotesFixtures", dependencies: ["GoodnotesDecoder"]),
    .testTarget(name: "GoodnotesDecoderTests", dependencies: ["GoodnotesDecoder", "GoodnotesFixtures"]),
    .testTarget(name: "GoodnotesImportTests", dependencies: ["GoodnotesDecoder", "GoodnotesImport", "GoodnotesFixtures", "InkCore", "InkLibrary"]),
    .testTarget(name: "InkCoreTests", dependencies: ["InkCore"]),
    .testTarget(name: "InkAskTests", dependencies: ["InkCore", "InkAsk"]),
    .testTarget(name: "InkLibraryTests", dependencies: ["InkCore", "InkLibrary", "InkRender"]),
    .testTarget(name: "InkImportTests", dependencies: ["InkCore", "InkLibrary", "InkRender", "InkImport"]),
    // Shader compile, instance packing, and the page layers rendered offscreen on the Mac's GPU against a CPU reference (skipped where there is no Metal device).
    .testTarget(name: "InkRenderTests", dependencies: ["InkCore", "InkRender", "InkAsk"]),
  ]
)
