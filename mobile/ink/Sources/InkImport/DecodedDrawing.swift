import Foundation
import InkCore

/// The kind of PencilKit ink a stroke was written with (only what changes how it maps).
public enum ImportedInkKind: Equatable {
  case pen
  /// PencilKit's marker (ravenh's removed highlighter): translucent.
  case marker
  case pencil
  case other(String)
}

/// One control point of a PencilKit stroke, in the drawing's own (natural) points with the stroke's transform already applied.
public struct DecodedPoint: Equatable {
  public var x: Double
  public var y: Double
  /// The rendered brush size at the point (pressure and speed already in it), natural points, the stroke's scale applied.
  public var width: Double
  public var height: Double
  public var force: Double
  /// The pen's azimuth (radians, in the drawing's axes, the stroke's rotation applied): which way the marker's chisel points.
  public var azimuth: Double

  public init(x: Double, y: Double, width: Double, height: Double, force: Double = 0, azimuth: Double = 0) {
    self.x = x; self.y = y; self.width = width; self.height = height; self.force = force; self.azimuth = azimuth
  }
}

/// One visible run of a PencilKit stroke (a stroke the partial eraser cut is several runs).
public struct DecodedStroke: Equatable {
  public var ink: ImportedInkKind
  public var color: RGBA
  public var points: [DecodedPoint]

  public init(ink: ImportedInkKind, color: RGBA, points: [DecodedPoint]) {
    self.ink = ink; self.color = color; self.points = points
  }
}

/// A PencilKit drawing as plain values, in drawing order: what the importer converts. PencilKit is read only in `PencilKitDrawingDecoder`.
public struct DecodedDrawing: Equatable {
  public var strokes: [DecodedStroke]
  /// Strokes of the file that had no visible point at all (fully masked or empty): counted, never silently lost.
  public var emptyStrokes: Int

  public init(strokes: [DecodedStroke], emptyStrokes: Int = 0) {
    self.strokes = strokes
    self.emptyStrokes = emptyStrokes
  }
}

/// Strategy: bytes of ravenh's per-page drawing file → a decoded drawing. A file that is not a drawing throws.
public protocol DrawingDecoder {
  func decode(_ data: Data) throws -> DecodedDrawing
}

public struct DrawingDecodeError: Error, Equatable, CustomStringConvertible {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var description: String { message }
}
