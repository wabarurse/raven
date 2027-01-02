import Foundation
import InkCore

/// The lassoed area as the glass shows it: the outline's points in the view for a camera (a page's origin in the notebook plus the outline in
/// page units, through the camera), so the mark follows pan, zoom and a turned screen without knowing about any of them. The same goes for a card's
/// frame and the ends of its line (`AskCardConnector`).
public enum AreaMark {
  public static func viewPolygon(outline: [Vec2], pageOrigin: Vec2, camera: Camera) -> [Vec2] {
    outline.map { camera.viewPoint(fromNotebook: $0 + pageOrigin) }
  }
}
