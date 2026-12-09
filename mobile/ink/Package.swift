// swift-tools-version:5.9
import PackageDescription

// InkEngine: the handwriting engine behind the ravenink app (mobile/ink).
// One-way dependencies: InkCore <- InkRender <- InkUI <- the app.
//   InkCore   pure Swift (Foundation + simd): model, layout, camera, movement. `swift test` runs it on the Mac.
//   InkRender Metal: shaders, page-layer renderers, the notebook renderer.
//   InkUI     UIKit: the Metal-backed view, touch recognizer, display link, HUD. (Compiled only where UIKit exists.)
let package = Package(
  name: "InkEngine",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [
    .library(name: "InkCore", targets: ["InkCore"]),
    .library(name: "InkRender", targets: ["InkRender"]),
    .library(name: "InkUI", targets: ["InkUI"]),
  ],
  targets: [
    .target(name: "InkCore"),
    .target(name: "InkRender", dependencies: ["InkCore"]),
    .target(name: "InkUI", dependencies: ["InkCore", "InkRender"]),
    .testTarget(name: "InkCoreTests", dependencies: ["InkCore"]),
    // Shader compile, instance packing and a GPU-vs-CPU coverage check (skipped where there is no Metal device).
    .testTarget(name: "InkRenderTests", dependencies: ["InkCore", "InkRender"]),
  ]
)
