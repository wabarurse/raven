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
}
