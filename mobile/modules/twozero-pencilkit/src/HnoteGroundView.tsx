import { requireNativeView } from 'expo'
import { forwardRef, useImperativeHandle, useRef } from 'react'
import type { ViewStyle } from 'react-native'
import { Platform, View } from 'react-native'

export type HnoteGroundTool = 'pen' | 'eraser' | 'lasso'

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
  /** Undo the last stroke on a specific page. */
  undo(pageId: string): Promise<void>
  /** Redo the last undone stroke on a specific page. */
  redo(pageId: string): Promise<void>
  /** Scroll/zoom-preserving jump to a page by index. */
  scrollToPage(index: number, animated?: boolean): Promise<void>
}

// `requireNativeView` (aka `requireNativeViewManager`) takes (moduleName,
// viewName?) — the module is still "TwozeroPencilkit" (unchanged), but since
// `TwozeroPencilkitModule` now registers a SECOND `View(...)` block alongside
// `TwozeroPencilkitView`, this one must be looked up by its own view name too
// (omitting it, as `PencilKitView.tsx` does for the module's original/only
// view, would resolve to a native view manager named after the module alone
// and fail to find this one).
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const NativeHnoteGroundView: React.ComponentType<HnoteGroundViewProps & { ref?: any }> | null =
  Platform.OS === 'ios'
    ? (requireNativeView('TwozeroPencilkit', 'TwozeroHnoteGroundView') as React.ComponentType<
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
      onPageLongPress,
      onImageTransformChanged,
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
        onPageLongPress={onPageLongPress}
        onImageTransformChanged={onImageTransformChanged}
        style={style}
      />
    )
  },
)

HnoteGroundView.displayName = 'HnoteGroundView'
