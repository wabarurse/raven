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
  }
}
