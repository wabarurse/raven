import Foundation
import InkCore
#if canImport(PencilKit)
import PencilKit
import CoreGraphics
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Reads a `PKDrawing` (what ravenh stores per page: `PKDrawing.dataRepresentation()`) into plain values. The only file that imports PencilKit.
///
/// A stroke's points are its path's control points with the stroke's `transform` applied (a lasso move or resize leaves the points and changes the transform;
/// the brush size scales with it). A partially erased stroke (`maskedPathRanges`, the stretches that still show) becomes one run per visible stretch, so what
/// was erased stays erased and nothing visible is dropped.
public struct PencilKitDrawingDecoder: DrawingDecoder {
  public init() {}

  public func decode(_ data: Data) throws -> DecodedDrawing {
    let drawing: PKDrawing
    do { drawing = try PKDrawing(data: data) } catch { throw DrawingDecodeError("not a PencilKit drawing: \(error.localizedDescription)") }
    var out: [DecodedStroke] = []
    var empty = 0
    for stroke in drawing.strokes {
      let runs = Self.runs(of: stroke)
      if runs.isEmpty { empty += 1 }
      out.append(contentsOf: runs)
    }
    return DecodedDrawing(strokes: out, emptyStrokes: empty)
  }

  static func runs(of stroke: PKStroke) -> [DecodedStroke] {
    let color = rgba(of: stroke.ink.color.cgColor)
    let kind: ImportedInkKind
    switch stroke.ink.inkType {
    case .marker: kind = .marker
    case .pen: kind = .pen
    case .pencil: kind = .pencil
    default: kind = .other(String(describing: stroke.ink.inkType))
    }
    let t = stroke.transform
    let scale = sqrt(abs(Double(t.a) * Double(t.d) - Double(t.b) * Double(t.c)))
    let turn = atan2(Double(t.b), Double(t.a))
    var points: [DecodedPoint] = []
    points.reserveCapacity(stroke.path.count)
    for p in stroke.path {
      let l = p.location.applying(t)
      points.append(DecodedPoint(
        x: Double(l.x), y: Double(l.y), width: Double(p.size.width) * scale, height: Double(p.size.height) * scale, force: Double(p.force), azimuth: Double(p.azimuth) + turn))
    }
    guard !points.isEmpty else { return [] }
    // `maskedPathRanges` are the stretches of the path that SHOW (the whole path for an unmasked stroke): a partially erased stroke has several.
    let visible = stroke.maskedPathRanges.map { Double($0.lowerBound)...Double($0.upperBound) }
    return PathSlicer.runs(of: points, visible: visible).map { DecodedStroke(ink: kind, color: color, points: $0) }
  }

  /// sRGB components, extended range kept (the colour is clamped where the stroke is made).
  static func rgba(of cg: CGColor) -> RGBA {
    let space = CGColorSpace(name: CGColorSpace.extendedSRGB) ?? CGColorSpaceCreateDeviceRGB()
    let converted = cg.converted(to: space, intent: .defaultIntent, options: nil) ?? cg
    let c = converted.components ?? [0, 0, 0, 1]
    if c.count >= 4 { return RGBA(Double(c[0]), Double(c[1]), Double(c[2]), Double(c[3])) }
    if c.count == 2 { return RGBA(Double(c[0]), Double(c[0]), Double(c[0]), Double(c[1])) }
    return RGBA(0, 0, 0, 1)
  }
}
#endif
