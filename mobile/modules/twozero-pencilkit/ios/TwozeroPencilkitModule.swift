import ExpoModulesCore

// Module registration — the View is defined in TwozeroPencilkitView.swift.
public class TwozeroPencilkitModule: Module {
  public func definition() -> ModuleDefinition {
    Name("TwozeroPencilkit")

    View(TwozeroPencilkitView.self) {
      Events("onDrawingChanged")

      // "pen" | "eraser" | "lasso" — eraser and lasso are both handled specially
      // in the view (custom whole-stroke erase, custom screenshot-capture lasso).
      Prop("tool") { (view: TwozeroPencilkitView, tool: String) in
        view.setTool(tool)
      }

      // Hex color string, e.g. "#FF0000", applied to pen strokes.
      Prop("color") { (view: TwozeroPencilkitView, hex: String) in
        view.setColor(hex)
      }

      Prop("strokeWidth") { (view: TwozeroPencilkitView, width: Double) in
        view.setStrokeWidth(width)
      }

      // Async functions callable via the JS ref
      AsyncFunction("exportDrawing") { (view: TwozeroPencilkitView, promise: Promise) in
        view.exportDrawing(promise: promise)
      }

      AsyncFunction("exportPreview") { (view: TwozeroPencilkitView, scale: Double, promise: Promise) in
        view.exportPreview(scale: scale, promise: promise)
      }

      AsyncFunction("loadDrawing") { (view: TwozeroPencilkitView, base64: String, promise: Promise) in
        view.loadDrawing(base64: base64, promise: promise)
      }

      AsyncFunction("clear") { (view: TwozeroPencilkitView, promise: Promise) in
        view.clearDrawing(promise: promise)
      }

      AsyncFunction("undo") { (view: TwozeroPencilkitView, promise: Promise) in
        view.undoDrawing(promise: promise)
      }

      AsyncFunction("redo") { (view: TwozeroPencilkitView, promise: Promise) in
        view.redoDrawing(promise: promise)
      }
    }

    View(TwozeroHnoteGroundView.self) {
      Events(
        "onDrawingChanged", "onActivePageChange", "onRequestCreatePage", "onPageLongPress",
        "onImageTransformChanged"
      )

      // Minimal per-page identity/state — see HnotePageRecord.swift.
      Prop("pages") { (view: TwozeroHnoteGroundView, pages: [HnotePageRecord]) in
        view.setPages(pages)
      }
      Prop("tool") { (view: TwozeroHnoteGroundView, tool: String) in
        view.setTool(tool)
      }
      Prop("color") { (view: TwozeroHnoteGroundView, hex: String) in
        view.setColor(hex)
      }
      Prop("strokeWidth") { (view: TwozeroHnoteGroundView, width: Double) in
        view.setStrokeWidth(width)
      }
      Prop("minZoom") { (view: TwozeroHnoteGroundView, value: Double) in
        view.minZoom = CGFloat(value)
      }
      Prop("maxZoom") { (view: TwozeroHnoteGroundView, value: Double) in
        view.maxZoom = CGFloat(value)
      }
      Prop("pageAspectRatio") { (view: TwozeroHnoteGroundView, value: Double) in
        view.pageAspectRatio = CGFloat(value)
      }
      Prop("pageMargin") { (view: TwozeroHnoteGroundView, value: Double) in
        view.pageMargin = CGFloat(value)
      }
      Prop("pageGap") { (view: TwozeroHnoteGroundView, value: Double) in
        view.pageGap = CGFloat(value)
      }

      // Page-keyed async functions — RN always passes which page it means,
      // since Ground hosts the whole document, not just one canvas.
      AsyncFunction("exportDrawing") { (view: TwozeroHnoteGroundView, pageId: String, promise: Promise) in
        view.exportDrawing(pageId: pageId, promise: promise)
      }
      AsyncFunction("exportPreview") { (view: TwozeroHnoteGroundView, pageId: String, scale: Double, promise: Promise) in
        view.exportPreview(pageId: pageId, scale: scale, promise: promise)
      }
      AsyncFunction("loadDrawing") { (view: TwozeroHnoteGroundView, pageId: String, base64: String, promise: Promise) in
        view.loadDrawing(pageId: pageId, base64: base64, promise: promise)
      }
      AsyncFunction("undo") { (view: TwozeroHnoteGroundView, pageId: String, promise: Promise) in
        view.undo(pageId: pageId, promise: promise)
      }
      AsyncFunction("redo") { (view: TwozeroHnoteGroundView, pageId: String, promise: Promise) in
        view.redo(pageId: pageId, promise: promise)
      }
      AsyncFunction("scrollToPage") { (view: TwozeroHnoteGroundView, index: Int, animated: Bool, promise: Promise) in
        view.scrollToPage(index: index, animated: animated, promise: promise)
      }
    }
  }
}
