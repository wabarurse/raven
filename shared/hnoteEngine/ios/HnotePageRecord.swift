import ExpoModulesCore

/// Minimal per-page data crossing the bridge for `TwozeroHnoteGroundView`'s
/// `pages` prop — just enough to identify and order pages. RN's full
/// `HnotePage` type has more fields (`hnoteId`, `position`, `drawingUrl`,
/// `previewUrl`, `createdAt`, `updatedAt`), but those are only needed
/// JS-side (e.g. to decide whether to call `loadDrawing` on a page) and are
/// never read here, so they're intentionally left undeclared. A nullable
/// `@Field var drawingUrl: String?` was tried here previously and silently
/// broke the *entire* array's conversion whenever any one page had a `null`
/// drawingUrl (a never-saved page): the JS `null` round-trips through
/// `Conversions.fromNSObject` as a doubly-wrapped `Optional<Any>`, which can
/// fail to cast cleanly to the field's `String?` type — and `updateProps`
/// swallows that thrown error via `try?`, so the prop update (and this whole
/// view's page list) just silently never applied. Extra JSON keys RN sends
/// that aren't declared here (like `drawingUrl`) are simply ignored during
/// Record hydration, so no JS-side change is needed to drop this field.
internal struct HnotePageRecord: Record {
  @Field var id: String = ""

  /// PDF-import backdrop for this page, or `""` if the page has none. Empty-string
  /// sentinel rather than `String?` — see the doc comment above re: nullable
  /// `@Field`s silently breaking the whole array's bridge conversion.
  @Field var backgroundUrl: String = ""

  /// Local file path/URI of this page's saved PencilKit drawing, or `""` if the
  /// page has never been saved. Empty-string sentinel rather than `String?` —
  /// same nullable-`@Field` footgun as `backgroundUrl` (see the doc comment
  /// above). RN sends `p.drawingUrl ?? ''`. The page loads and renders this
  /// itself (see `HnotePageView.setDrawingUrl`) so strokes are on screen the
  /// moment the page paints, instead of a later imperative RN round-trip.
  @Field var drawingUrl: String = ""

  /// Procedural page template: "blank" | "dark" | "grid" | "lined". Ignored
  /// when `backgroundUrl` (a PDF import) is set — the imported page covers it.
  /// Drawn natively by `TemplateBackgroundView` (no PNG asset, crisp at any zoom).
  @Field var template: String = "blank"

  /// Movable/resizable image layers on this page. RN always sends an array (empty
  /// when there are none), so no nullability footgun here.
  @Field var images: [HnoteImageRecord] = []
}

/// One movable, resizable, rotatable image layer on a page. x/y/width/height are
/// normalized 0..1 fractions of the page's rendered size (top-left anchored),
/// rotation is radians — matches `internal/hnotes/service.go`'s `HnotePageImage` DTO.
internal struct HnoteImageRecord: Record {
  @Field var id: String = ""
  @Field var url: String = ""
  @Field var x: Double = 0
  @Field var y: Double = 0
  @Field var width: Double = 0
  @Field var height: Double = 0
  @Field var rotation: Double = 0
}
