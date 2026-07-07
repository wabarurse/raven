import { requireNativeView } from 'expo'
import { forwardRef, useImperativeHandle, useRef } from 'react'
import type { ViewStyle } from 'react-native'
import { Platform, View } from 'react-native'

export type HnoteGroundTool = 'pen' | 'eraser' | 'lasso' | 'lassoRect'

export interface HnoteGroundImage {
  id: string
  url: string
  /** Normalized 0..1 fractions of the page's rendered size, top-left anchored. */
  x: number
  y: number
  width: number
  height: number
  /** Radians. */
  rotation: number
}

export interface HnoteGroundPage {
  id: string
  drawingUrl?: string | null
  /** PDF-import backdrop rendered behind the drawing canvas, or null/undefined for a blank page. */
  backgroundUrl?: string | null
  /** Procedural page template: 'blank' | 'dark' | 'grid' | 'lined'. Ignored when
   * backgroundUrl is set. */
  template?: string
  /** Movable/resizable/rotatable image layers on this page. */
  images?: HnoteGroundImage[]
}

export interface HnoteGroundViewProps {
  pages: HnoteGroundPage[]
  /** Active drawing tool, applied to every page. "eraser" deletes whole strokes on contact. */
  tool?: HnoteGroundTool
  /** Hex color (e.g. "#FF0000") applied to pen strokes on every page. */
  color?: string
  /** Stroke width in points, applied to pen strokes on every page. */
  strokeWidth?: number
  /** Minimum page-width zoom, as a fraction of screen width (e.g. 0.5 = 50%). */
  minZoom?: number
  /** Maximum page-width zoom, as a fraction of screen width (e.g. 5.0 = 500%). */
  maxZoom?: number
  pageAspectRatio?: number
  pageMargin?: number
  pageGap?: number
  /** Fires on every stroke add/erase — used to drive per-page debounced auto-save. */
  onDrawingChanged?: (event: { nativeEvent: { pageId: string } }) => void
  /** Fires when the page centered in the viewport changes. */
  onActivePageChange?: (event: { nativeEvent: { pageId: string; index: number } }) => void
  /** Fires once when scrolling nears the bottom of the document. */
  onRequestCreatePage?: () => void
  /** Fires when an eraser stroke lifts — used to auto-revert the tool to pen. */
  onRequestPenTool?: () => void
  /** Fires on a long-press of a page (used to confirm-then-delete it). */
  onPageLongPress?: (event: { nativeEvent: { pageId: string } }) => void
  /** Fires once a finger drag/pinch/rotation on an image layer ends, with its final normalized geometry. */
  onImageTransformChanged?: (event: {
    nativeEvent: {
      pageId: string
      imageId: string
      x: number
      y: number
      width: number
      height: number
      rotation: number
    }
  }) => void
  /** Fires with a temp PNG file path after the lasso menu's "Screenshot" action. */
  onSelectionScreenshot?: (event: { nativeEvent: { pageId: string; path: string } }) => void
  /** Fires when an image layer's red X (delete) handle is tapped. */
  onImageDeleteRequested?: (event: {
    nativeEvent: { pageId: string; imageId: string }
  }) => void
  /** Fires when a finger long-press Paste inserts a clipboard image — adds it
   * as an image layer via the existing addPageImage pipeline. Pasted PencilKit
   * strokes are handled natively (no event). `aspectRatio` = height/width;
   * `x`/`y` are normalized 0..1 page fractions at the tap point (layer center). */
  onPasteImage?: (event: {
    nativeEvent: {
      pageId: string
      path: string
      aspectRatio: number
      x: number
      y: number
    }
  }) => void
  style?: ViewStyle
}

export interface HnoteGroundViewRef {
  /** Export a page's raw PKDrawing binary as a base64 string. */
  exportDrawing(pageId: string): Promise<string>
  /**
   * Export a PNG rendering of a page's drawing as a base64 string.
   * @param scale Pixel scale factor (default 2 for @2x).
   */
  exportPreview(pageId: string, scale?: number): Promise<string>
  /** Load a PKDrawing from a base64 string into a specific page. */
  loadDrawing(pageId: string, base64: string): Promise<void>
  /** Load a PKDrawing directly from a local file (file:// URI or path). */
  loadDrawingFromFile(pageId: string, path: string): Promise<void>
  /** Export a page's raw PKDrawing binary straight to a local file. */
  exportDrawingToFile(pageId: string, path: string): Promise<string>
  /** Export a PNG rendering of a page straight to a local file. */
  exportPreviewToFile(pageId: string, scale: number, path: string): Promise<string>
  /** Undo the last stroke on a specific page. */
  undo(pageId: string): Promise<void>
  /** Redo the last undone stroke on a specific page. */
  redo(pageId: string): Promise<void>
  /** Scroll/zoom-preserving jump to a page by index. */
  scrollToPage(index: number, animated?: boolean): Promise<void>
}

// `requireNativeView` takes (moduleName, viewName?). TwozeroHnoteGroundView is
// now the module's ONLY registered View (the old single-page
// TwozeroPencilkitView was deleted), so it's registered under the module name
// alone — passing a second view-name arg here would look up a manager that no
// longer exists and leave the whole canvas unmounted (no pencil input at all).
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const NativeHnoteGroundView: React.ComponentType<HnoteGroundViewProps & { ref?: any }> | null =
  Platform.OS === 'ios'
    ? (requireNativeView('TwozeroPencilkit') as React.ComponentType<
        HnoteGroundViewProps & { ref?: React.Ref<HnoteGroundViewRef> }
      >)
    : null

export const HnoteGroundView = forwardRef<HnoteGroundViewRef, HnoteGroundViewProps>(
  (
    {
      pages,
      tool = 'pen',
      color = '#000000',
      strokeWidth = 4,
      minZoom = 0.5,
      maxZoom = 5,
      pageAspectRatio = 8.5 / 11,
      pageMargin = 16,
      pageGap = 24,
      onDrawingChanged,
      onActivePageChange,
      onRequestCreatePage,
      onRequestPenTool,
      onPageLongPress,
      onImageTransformChanged,
      onSelectionScreenshot,
      onImageDeleteRequested,
      onPasteImage,
      style,
    },
    ref,
  ) => {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const nativeRef = useRef<any>(null)

    useImperativeHandle(ref, () => ({
      exportDrawing: (pageId: string) => nativeRef.current?.exportDrawing(pageId) as Promise<string>,
      exportPreview: (pageId: string, scale = 2) =>
        nativeRef.current?.exportPreview(pageId, scale) as Promise<string>,
      loadDrawing: (pageId: string, base64: string) =>
        nativeRef.current?.loadDrawing(pageId, base64) as Promise<void>,
      loadDrawingFromFile: (pageId: string, path: string) =>
        nativeRef.current?.loadDrawingFromFile(pageId, path) as Promise<void>,
      exportDrawingToFile: (pageId: string, path: string) =>
        nativeRef.current?.exportDrawingToFile(pageId, path) as Promise<string>,
      exportPreviewToFile: (pageId: string, scale: number, path: string) =>
        nativeRef.current?.exportPreviewToFile(pageId, scale, path) as Promise<string>,
      undo: (pageId: string) => nativeRef.current?.undo(pageId) as Promise<void>,
      redo: (pageId: string) => nativeRef.current?.redo(pageId) as Promise<void>,
      scrollToPage: (index: number, animated = true) =>
        nativeRef.current?.scrollToPage(index, animated) as Promise<void>,
    }))

    if (!NativeHnoteGroundView) {
      return <View style={style} />
    }

    // The native `HnotePageRecord.backgroundUrl` field is a non-optional
    // Swift `String` (see that file's doc comment on why — a nullable field
    // there previously broke the *entire* `pages` array's bridge conversion
    // silently). `HnoteGroundPage.backgroundUrl` is typed `string | null` on
    // the JS side for caller convenience, so it must be coerced to `''` here,
    // right before crossing the bridge, rather than push that requirement
    // onto every caller.
    const nativePages = pages.map((page) => ({
      ...page,
      backgroundUrl: page.backgroundUrl ?? '',
      // Same non-optional-Swift-`String` coercion as backgroundUrl: the native
      // page loads/renders this itself so strokes appear the instant the page
      // paints (no imperative round-trip). '' = never-saved page.
      drawingUrl: page.drawingUrl ?? '',
      template: page.template ?? 'blank',
      images: page.images ?? [],
    }))

    return (
      <NativeHnoteGroundView
        ref={nativeRef}
        pages={nativePages}
        tool={tool}
        color={color}
        strokeWidth={strokeWidth}
        minZoom={minZoom}
        maxZoom={maxZoom}
        pageAspectRatio={pageAspectRatio}
        pageMargin={pageMargin}
        pageGap={pageGap}
        onDrawingChanged={onDrawingChanged}
        onActivePageChange={onActivePageChange}
        onRequestCreatePage={onRequestCreatePage}
        onRequestPenTool={onRequestPenTool}
        onPageLongPress={onPageLongPress}
        onImageTransformChanged={onImageTransformChanged}
        onSelectionScreenshot={onSelectionScreenshot}
        onImageDeleteRequested={onImageDeleteRequested}
        onPasteImage={onPasteImage}
        style={style}
      />
    )
  },
)

HnoteGroundView.displayName = 'HnoteGroundView'
