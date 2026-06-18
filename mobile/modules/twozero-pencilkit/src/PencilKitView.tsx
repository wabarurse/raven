import { requireNativeView } from 'expo'
import { forwardRef, useImperativeHandle, useRef } from 'react'
import type { ViewStyle } from 'react-native'
import { Platform, View } from 'react-native'

export type PencilKitTool = 'pen' | 'eraser' | 'lasso'

export interface PencilKitViewProps {
  /** Active drawing tool. "eraser" deletes whole strokes on contact, not partial ink. */
  tool?: PencilKitTool
  /** Hex color (e.g. "#FF0000") applied to pen strokes. */
  color?: string
  /** Stroke width in points, applied to pen strokes. */
  strokeWidth?: number
  /** Fires on every stroke add/erase — used to drive debounced auto-save. */
  onDrawingChanged?: () => void
  style?: ViewStyle
}

export interface PencilKitViewRef {
  /** Export the raw PKDrawing binary as a base64 string. */
  exportDrawing(): Promise<string>
  /**
   * Export a PNG rendering of the drawing as a base64 string.
   * @param scale Pixel scale factor (default 2 for @2x).
   */
  exportPreview(scale?: number): Promise<string>
  /** Load a PKDrawing from a base64 string. */
  loadDrawing(base64: string): Promise<void>
  /** Clear all strokes. */
  clear(): Promise<void>
  /** Undo the last stroke. */
  undo(): Promise<void>
  /** Redo the last undone stroke. */
  redo(): Promise<void>
}

// Must match the Expo Module's registered Name() ("TwozeroPencilkit" in
// TwozeroPencilkitModule.swift), not the Swift View class name — getViewConfig()
// looks up the view by module name, not by the View()'s Swift type.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const NativePencilKitView: React.ComponentType<PencilKitViewProps & { ref?: any }> | null =
  Platform.OS === 'ios'
    ? (requireNativeView('TwozeroPencilkit') as React.ComponentType<
        PencilKitViewProps & { ref?: React.Ref<PencilKitViewRef> }
      >)
    : null

export const PencilKitView = forwardRef<PencilKitViewRef, PencilKitViewProps>(
  ({ tool = 'pen', color = '#000000', strokeWidth = 4, onDrawingChanged, style }, ref) => {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const nativeRef = useRef<any>(null)

    useImperativeHandle(ref, () => ({
      exportDrawing: () => nativeRef.current?.exportDrawing() as Promise<string>,
      exportPreview: (scale = 2) => nativeRef.current?.exportPreview(scale) as Promise<string>,
      loadDrawing: (base64: string) => nativeRef.current?.loadDrawing(base64) as Promise<void>,
      clear: () => nativeRef.current?.clear() as Promise<void>,
      undo: () => nativeRef.current?.undo() as Promise<void>,
      redo: () => nativeRef.current?.redo() as Promise<void>,
    }))

    if (!NativePencilKitView) {
      return <View style={style} />
    }

    return (
      <NativePencilKitView
        ref={nativeRef}
        tool={tool}
        color={color}
        strokeWidth={strokeWidth}
        onDrawingChanged={onDrawingChanged}
        style={style}
      />
    )
  },
)

PencilKitView.displayName = 'PencilKitView'
