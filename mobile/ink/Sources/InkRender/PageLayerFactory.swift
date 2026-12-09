import Foundation
import InkCore

/// Factory: builds the layer stack that draws a page, from the page's paper. Step 2 adds a
/// stroke layer by a factory (or a decorator of the default one) that wraps the stack with it;
/// the notebook renderer is not touched.
public protocol PageLayerFactory {
  func makeRenderer(for paper: PaperSpec) throws -> PageLayerRenderer
}

public struct DefaultPageLayerFactory: PageLayerFactory {
  public let context: MetalContext

  public init(context: MetalContext) { self.context = context }

  /// fill, then the ruling the paper asks for, all under a shadow.
  public func makeRenderer(for paper: PaperSpec) throws -> PageLayerRenderer {
    var layer: PageLayerRenderer = try PaperFillLayer(context: context)
    if case .grid = paper.ruling { layer = try GridRulingDecorator(wrapping: layer, context: context) }
    return try PageShadowDecorator(wrapping: layer, context: context)
  }
}
