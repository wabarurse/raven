import { useRef, useState, type ComponentType, type ReactElement, type ReactNode } from 'react'
import {
  ActivityIndicator,
  Image,
  Linking,
  NativeModules,
  PanResponder,
  StyleSheet,
  Text,
  TouchableOpacity,
  View,
  type LayoutChangeEvent,
} from 'react-native'

const MIN_SIZE = 80
const DEFAULT_IMAGE_HEIGHT = 240
const DEFAULT_PDF_HEIGHT = 600

type Size = { width: number; height: number }

function isWebViewNativeModuleAvailable(): boolean {
  return !!NativeModules.RNCWebViewModule
}

type WebViewComponentType = ComponentType<{
  source: { uri: string }
  style: object
  scrollEnabled?: boolean
  nestedScrollEnabled?: boolean
  originWhitelist?: string[]
  startInLoadingState?: boolean
  renderLoading?: () => ReactElement
}>

function loadWebViewComponent(): WebViewComponentType | null {
  if (!isWebViewNativeModuleAvailable()) return null
  try {
    // Lazy require so we don't touch the native module until PDF embed renders.
    return require('react-native-webview').WebView as WebViewComponentType
  } catch {
    return null
  }
}

/** WAB-192: a size persisted in the markdown (`![alt|WxH](src)`), applied on first layout. */
export type EmbedInitialSize = { width?: number | null; height?: number | null }

function useResizableEmbed(
  defaultHeight: number,
  initial?: EmbedInitialSize,
  onResizeEnd?: (size: Size) => void,
) {
  const initialHeight = initial?.height ?? defaultHeight
  const [size, setSize] = useState<Size | null>(null)
  const sizeRef = useRef<Size | null>(null)
  sizeRef.current = size
  const startRef = useRef({ size: { width: 0, height: initialHeight }, x: 0, y: 0 })
  const onResizeEndRef = useRef(onResizeEnd)
  onResizeEndRef.current = onResizeEnd

  const panHandlers = useRef(
    PanResponder.create({
      onStartShouldSetPanResponder: () => true,
      onMoveShouldSetPanResponder: () => true,
      onPanResponderTerminationRequest: () => false,
      onPanResponderGrant: (_, g) => {
        const current = sizeRef.current ?? startRef.current.size
        startRef.current = { size: current, x: g.x0, y: g.y0 }
      },
      onPanResponderMove: (_, g) => {
        const dx = g.moveX - startRef.current.x
        const dy = g.moveY - startRef.current.y
        setSize({
          width: Math.max(MIN_SIZE, startRef.current.size.width + dx),
          height: Math.max(MIN_SIZE, startRef.current.size.height + dy),
        })
      },
      // Persist the final size into the note (same `|WxH` markdown as desktop).
      onPanResponderRelease: () => {
        if (sizeRef.current) onResizeEndRef.current?.(sizeRef.current)
      },
      onPanResponderTerminate: () => {
        if (sizeRef.current) onResizeEndRef.current?.(sizeRef.current)
      },
    }),
  ).current.panHandlers

  function onContainerLayout(e: LayoutChangeEvent) {
    if (sizeRef.current) return
    const width = e.nativeEvent.layout.width
    if (width <= 0) return
    // Text width by default; a persisted width is honoured but never wider than the text.
    const persisted = initial?.width ?? null
    setSize({ width: persisted ? Math.min(persisted, width) : width, height: initialHeight })
  }

  return { size, initialHeight, panHandlers, onContainerLayout }
}

function ResizeHandle({ panHandlers }: { panHandlers: ReturnType<typeof PanResponder.create>['panHandlers'] }) {
  return (
    <View
      {...panHandlers}
      style={embedStyles.resizeHandle}
      accessibilityLabel="Drag to resize"
    />
  )
}

function EmbedFrame({
  size,
  initialHeight,
  panHandlers,
  onContainerLayout,
  label,
  children,
}: {
  size: Size | null
  initialHeight: number
  panHandlers: ReturnType<typeof PanResponder.create>['panHandlers']
  onContainerLayout: (e: LayoutChangeEvent) => void
  label: string
  children: ReactNode
}) {
  return (
    <View style={embedStyles.wrapper} onLayout={onContainerLayout}>
      <View
        style={[
          embedStyles.inner,
          size ? { width: size.width, height: size.height } : { width: '100%', height: initialHeight },
        ]}
      >
        {children}
        {size ? <ResizeHandle panHandlers={panHandlers} /> : null}
      </View>
      {label ? <Text style={embedStyles.caption}>{label}</Text> : null}
    </View>
  )
}

export function ResizableImageEmbed({
  src,
  alt,
  initialSize,
  onResizeEnd,
}: {
  src: string
  alt: string
  initialSize?: EmbedInitialSize
  onResizeEnd?: (size: Size) => void
}) {
  const { size, initialHeight, panHandlers, onContainerLayout } = useResizableEmbed(
    DEFAULT_IMAGE_HEIGHT,
    initialSize,
    onResizeEnd,
  )

  return (
    <EmbedFrame
      size={size}
      initialHeight={initialHeight}
      panHandlers={panHandlers}
      onContainerLayout={onContainerLayout}
      label={alt}
    >
      <Image
        source={{ uri: src }}
        style={StyleSheet.absoluteFill}
        resizeMode="contain"
        accessibilityLabel={alt || undefined}
      />
    </EmbedFrame>
  )
}

function PdfWebView({ pdfUrl }: { pdfUrl: string }) {
  const WebView = loadWebViewComponent()
  if (!WebView) return null

  return (
    <WebView
      source={{ uri: pdfUrl }}
      style={StyleSheet.absoluteFill}
      scrollEnabled
      nestedScrollEnabled
      originWhitelist={['*']}
      startInLoadingState
      renderLoading={() => (
        <View style={embedStyles.webviewLoading}>
          <ActivityIndicator color="#737373" />
        </View>
      )}
    />
  )
}

export function ResizablePdfEmbed({
  pdfUrl,
  thumbnailUrl,
  label,
  initialSize,
  onResizeEnd,
}: {
  pdfUrl: string
  thumbnailUrl: string
  label: string
  initialSize?: EmbedInitialSize
  onResizeEnd?: (size: Size) => void
}) {
  const { size, initialHeight, panHandlers, onContainerLayout } = useResizableEmbed(
    DEFAULT_PDF_HEIGHT,
    initialSize,
    onResizeEnd,
  )
  const canUseInlinePdf = isWebViewNativeModuleAvailable()

  if (!canUseInlinePdf) {
    return (
      <View style={embedStyles.wrapper}>
        <View style={embedStyles.fallbackThumb}>
          <Image source={{ uri: thumbnailUrl }} style={embedStyles.fallbackThumbImg} resizeMode="contain" />
        </View>
        <TouchableOpacity style={embedStyles.pdfBtn} onPress={() => Linking.openURL(pdfUrl)}>
          <Text style={embedStyles.pdfBtnText}>View PDF</Text>
        </TouchableOpacity>
        {label ? <Text style={embedStyles.caption}>{label}</Text> : null}
      </View>
    )
  }

  return (
    <EmbedFrame
      size={size}
      initialHeight={initialHeight}
      panHandlers={panHandlers}
      onContainerLayout={onContainerLayout}
      label={label}
    >
      {size ? (
        <PdfWebView pdfUrl={pdfUrl} />
      ) : (
        <View style={embedStyles.webviewLoading}>
          <ActivityIndicator color="#737373" />
        </View>
      )}
    </EmbedFrame>
  )
}

const embedStyles = StyleSheet.create({
  wrapper: {
    width: '100%',
    marginVertical: 8,
    borderRadius: 8,
    overflow: 'hidden',
    backgroundColor: '#171717',
    borderWidth: 1,
    borderColor: '#262626',
  },
  inner: {
    position: 'relative',
    alignSelf: 'flex-start',
    overflow: 'hidden',
    backgroundColor: '#0a0a0a',
  },
  webviewLoading: {
    ...StyleSheet.absoluteFill,
    alignItems: 'center',
    justifyContent: 'center',
    backgroundColor: '#171717',
  },
  resizeHandle: {
    position: 'absolute',
    bottom: 4,
    right: 4,
    width: 18,
    height: 18,
    zIndex: 10,
    borderRightWidth: 2,
    borderBottomWidth: 2,
    borderColor: '#555',
    borderRadius: 0,
  },
  caption: {
    fontSize: 12,
    color: '#737373',
    padding: 8,
    borderTopWidth: 1,
    borderTopColor: '#262626',
  },
  pdfBtn: {
    alignItems: 'center',
    paddingVertical: 10,
    backgroundColor: '#1a2a3a',
    borderTopWidth: 1,
    borderTopColor: '#262626',
  },
  pdfBtnText: { fontSize: 13, color: '#60a5fa', fontWeight: '600' },
  fallbackThumb: {
    width: '100%',
    height: 220,
    backgroundColor: '#0a0a0a',
  },
  fallbackThumbImg: { width: '100%', height: '100%' },
})
