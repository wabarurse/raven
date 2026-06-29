# Fix files-in-notes / files-in-hnotes UX

## Context

Phase 4a (`backend/internal/files/`) and the hnotes page/image migrations (`0006`/`0007`) were built, but the resulting product surface is wrong:

- Mobile exposes a **standalone Files tab** (`(tabs)/files/index.tsx`, `files/[id].tsx`) with its own browse/upload/delete UI. Per the user, files are never a top-level concept — they only exist as attachments inside notes (markdown embeds) or hnotes (PDF pages / movable image layers). This tab must go.
- Desktop's note editor (`NoteEditor.tsx` + `lib/fileEmbedExtension.ts`) already does the right thing: drag-and-drop and paste of images/PDFs insert a markdown embed via `useUploadFile`. No changes needed there.
- The backend hnotes service (`internal/hnotes/service.go`) already implements exactly the desired model: `ImportPDF` rasterizes a PDF and appends one `hnote_pages` row per page with `background_key` (a fixed backdrop you draw over); `AddPageImage`/`UpdatePageImage` give a movable/resizable image layer (`x,y,width,height,rotation`, normalized 0..1) per page. **None of this is wired into any UI.** Drawing/editing of hnotes only happens on the iPad app (`mobile/src/app/hnotes/[id].tsx`, backed by the native `twozero-pencilkit` Expo module) — desktop's `HnoteViewer.tsx` is a read-only preview. So this UI work belongs entirely in the mobile app, including new native Swift code in `mobile/modules/twozero-pencilkit/ios/`.
- Mobile's note editor (`mobile/src/app/notes/[id].tsx`) is a bare `TextInput` with zero embed support. Investigated adding paste support to mirror desktop, but this RN/Expo version's `TextInput` has no paste-interception event at all (confirmed: no `onPaste` in `node_modules/react-native/Libraries/Components/TextInput/TextInput.js` or its type defs) — true paste support needs new native iOS code. **Per user decision, mobile note embeds are out of scope for this pass.**

No backend changes are needed — the API surface is already correct; this is purely a frontend/native problem.

## 1. Mobile: delete the standalone Files tab

- Delete `mobile/src/app/(tabs)/files/index.tsx` and `mobile/src/app/files/[id].tsx`.
- Remove the `files` `<Tabs.Screen>` entry from `mobile/src/app/(tabs)/_layout.tsx`.
- Trim `mobile/src/hooks/useFiles.ts`: drop `useFiles`/`useFile`/`useDeleteFile` (only used by the deleted screens). Nothing else in the mobile app currently uploads a generic file, so for this pass the file can be deleted entirely — confirmed via grep that no other mobile file imports from `@/hooks/useFiles`.
- `backend/internal/files/*` stays as-is (still a valid attachment store for future note embeds).

## 2. Mobile: extend hnote types for background/images

`mobile/src/lib/api/types.ts` — `HnotePage` is currently missing fields the backend already returns. Add:

```ts
export type HnotePageImage = {
  id: string
  x: number
  y: number
  width: number
  height: number
  rotation: number
  url: string
  createdAt: string
  updatedAt: string
}

export type HnotePage = {
  // ...existing fields
  backgroundUrl: string | null
  images: HnotePageImage[]
}
```

## 3. Mobile: new hnotes hooks

In `mobile/src/hooks/useHnotes.ts`, following the existing `useUploadPageDrawing` multipart pattern:

- `useImportPdf(hnoteId)` — `POST /api/hnotes/:id/import-pdf` with a `pdf` form field, invalidates `hnoteKeys.pages(hnoteId)`.
- `useAddPageImage(hnoteId, pageId)` — `POST /api/hnotes/:id/pages/:pageId/images` with `image`, `x`, `y`, `width`, `height` form fields, invalidates pages.
- `useUpdatePageImage(hnoteId, pageId)` — `PATCH /api/hnotes/:id/pages/:pageId/images/:imageId` with a JSON body of changed fields (debounced caller-side, mirroring the existing drawing autosave debounce).
- `useDeletePageImage(hnoteId, pageId)` — `DELETE .../images/:imageId`.

## 4. Native iOS: background image + movable image layers

`mobile/modules/twozero-pencilkit/ios/`:

**`HnotePageRecord.swift`** — the file's own comment documents a real footgun: a nullable `@Field var x: String?` previously broke the *entire* page array's bridge conversion whenever any page had `null` for that field. Avoid repeating that: add
```swift
@Field var backgroundUrl: String = ""   // empty string sentinel for "no background", not optional
@Field var images: [HnoteImageRecord] = []  // RN always sends an array, even if empty
```
plus a new `HnoteImageRecord: Record` with `id: String`, `url: String`, `x/y/width/height/rotation: Double`.

**`HnotePageView.swift`**:
- Add a background `UIImageView` behind `canvasView`, loaded via a plain `URLSession.shared.dataTask` keyed off `backgroundUrl` (no extra dependency needed — these are small PNGs, unlike the multi-MB PKDrawing binaries that motivated the disk-download workaround in the RN screen).
- Add one `UIImageView` per image-layer record, each wrapped so it can be panned/pinched/rotated by finger:
  - `UIPanGestureRecognizer` + `UIPinchGestureRecognizer` + `UIRotationGestureRecognizer` on each image subview, computing position in normalized 0..1 page-fraction coordinates (matching the existing `x,y,width,height,rotation` semantics from `internal/hnotes/service.go`'s `HnotePageImage` doc comment).
  - These recognizers only see finger touches (same `allowedTouchTypes` restriction used elsewhere in this file) and must take priority over `TwozeroHnoteGroundView`'s document-level pan/pinch when a touch starts inside an image's bounds — use `gestureRecognizer(_:shouldRecognizeSimultaneouslyWith:)` / `requireGestureRecognizerToFail` so a touch on an image is claimed by the image, not the scroll view.
  - On gesture `.ended`, fire a new `onImageTransformChanged` callback (mirrors the existing `onDrawingChanged` closure wiring) with the final normalized geometry; RN debounces and PATCHes via `useUpdatePageImage`.
- **Preview correctness fix**: `exportPreview` currently renders only `canvasView.drawing.image(...)` — strokes only, no background/images. Once those layers exist, change it to render the whole page view's hierarchy (`UIGraphicsImageRenderer` snapshotting `self` / the page view, not just the canvas) so the page-0 cover thumbnail and per-page preview actually reflect what's on the page.

**`TwozeroHnoteGroundView.swift`**: thread `backgroundUrl`/`images` through `setPages`, forward the new `onImageTransformChanged` event up via `EventDispatcher` the same way `onDrawingChanged`/`onActivePageChange` are forwarded today.

**TS layer** (`mobile/modules/twozero-pencilkit/src/HnoteGroundView.tsx`): extend `HnoteGroundPage` with `backgroundUrl?: string | null` and `images?: { id, url, x, y, width, height, rotation }[]`; add `onImageTransformChanged?: (event: { nativeEvent: { pageId, imageId, x, y, width, height, rotation } }) => void` to props, forwarded straight through like the other event props.

## 5. Mobile: wire up the hnote editor screen

`mobile/src/app/hnotes/[id].tsx`:
- Pass `backgroundUrl`/`images` through when building the `pages` prop for `HnoteGroundView`.
- Add two toolbar actions next to the existing pen/eraser/lasso tools:
  - **Import PDF** → `expo-document-picker` (`application/pdf` type, same pattern the deleted Files screen used) → `useImportPdf(id).mutate(formData)`.
  - **Add Image** → `expo-document-picker` (image types) → `useAddPageImage(id, activePageId).mutate(formData)` with a sensible default placement (e.g. centered, `width: 0.4`, `height` derived from the image's aspect ratio).
- Handle `onImageTransformChanged` from `HnoteGroundView` by debouncing (same `AUTOSAVE_DEBOUNCE_MS` pattern already in this file) into `useUpdatePageImage(...).mutate(...)`.

## Verification

- `cd backend && go build ./...` (sanity-check no backend files were touched/broken).
- `cd mobile && npx tsc --noEmit` for the type/hook changes.
- Native iOS changes can't be verified by this agent (no Xcode/simulator here) — after implementation, you'll need to build in Xcode (`mobile/ios`) and manually test on a real iPad (Apple Pencil + finger gestures need real hardware) per [[run]]/[[verify]] skill guidance: import a multi-page PDF into an hnote, confirm pages appear with the rendered backdrop and you can draw over them; add an image, confirm it can be dragged/pinched/rotated with a finger without triggering document pan/zoom, and that the change persists after navigating away and back; confirm the hnote's list-view thumbnail and per-page preview reflect the background+image, not just strokes.
- Confirm via `grep -rn "useFiles\|files/" mobile/src` that nothing still references the deleted Files screens/hooks.
