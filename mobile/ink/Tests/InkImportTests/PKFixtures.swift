import Foundation
import CoreGraphics
#if canImport(PencilKit)
import PencilKit
#if canImport(UIKit)
import UIKit
typealias PlatformColor = UIColor
#else
import AppKit
typealias PlatformColor = NSColor
#endif

/// Real PKDrawings, built and serialised the way ravenh's files are (`PKDrawing.dataRepresentation()`).
enum PKFixtures {
  struct P { var x: CGFloat; var y: CGFloat; var size: CGFloat = 4; var force: CGFloat = 0.5 }

  static func path(_ points: [P]) -> PKStrokePath {
    let controls = points.enumerated().map { i, p in
      PKStrokePoint(location: CGPoint(x: p.x, y: p.y), timeOffset: TimeInterval(i) * 0.004, size: CGSize(width: p.size, height: p.size), opacity: 1, force: p.force, azimuth: 0, altitude: .pi / 2)
    }
    return PKStrokePath(controlPoints: controls, creationDate: Date(timeIntervalSince1970: 1_700_000_000))
  }

  static func stroke(_ points: [P], type: PKInk.InkType = .pen, color: PlatformColor = PlatformColor(red: 1, green: 0.5, blue: 0.25, alpha: 1), transform: CGAffineTransform = .identity) -> PKStroke {
    PKStroke(ink: PKInk(type, color: color), path: path(points), transform: transform, mask: nil)
  }

  /// A horizontal line of `count` points from x0 to x1 at height y, brush size `size`.
  static func line(from x0: CGFloat, to x1: CGFloat, y: CGFloat, count: Int = 40, size: CGFloat = 4) -> [P] {
    (0..<count).map { i in P(x: x0 + (x1 - x0) * CGFloat(i) / CGFloat(count - 1), y: y, size: size) }
  }

  /// A circle of radius r about (cx, cy): a loop.
  static func circle(cx: CGFloat, cy: CGFloat, r: CGFloat, count: Int = 60, size: CGFloat = 3) -> [P] {
    (0..<count).map { i in
      let a = 2 * CGFloat.pi * CGFloat(i) / CGFloat(count - 1)
      return P(x: cx + r * cos(a), y: cy + r * sin(a), size: size * (0.6 + 0.4 * CGFloat(i) / CGFloat(count)))
    }
  }

  static func data(_ strokes: [PKStroke]) -> Data { PKDrawing(strokes: strokes).dataRepresentation() }

  /// `count` short strokes spread over a page: a dense page.
  static func dense(count: Int, width: CGFloat = 788, height: CGFloat = 1020) -> [PKStroke] {
    (0..<count).map { i in
      let x = CGFloat((i * 37) % Int(width - 60)) + 10
      let y = CGFloat((i * 53) % Int(height - 10)) + 5
      return stroke((0..<8).map { j in P(x: x + CGFloat(j) * 6, y: y + sin(CGFloat(j)) * 3, size: 2 + CGFloat(j % 3)) })
    }
  }
}
#endif
