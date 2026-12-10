import Foundation

/// What lives on the pages of a notebook, as the page-item layer sees it: one store per kind of content. A page item (a set of
/// strokes today, a set of images next) reads and edits the store of its own kind through this context, so no item API names the stroke
/// store: a kind that needs a store of its own adds a requirement here and a conformer provides it. The notebook's `NotebookContent`
/// is the one in the app; a test may pass a context of its own (a recording one, one with fewer pages).
public protocol PageContent: AnyObject {
  /// The strokes of every page.
  var strokes: StrokeStore { get }
  /// The images of every page.
  var images: ImageStore { get }
}

/// The notebook's content: the stores the app, the tools, the commands and the renderer share.
public final class NotebookContent: PageContent {
  public let strokes: StrokeStore
  public let images: ImageStore

  public init(strokes: StrokeStore, images: ImageStore = ImageStore()) {
    self.strokes = strokes
    self.images = images
  }
}
