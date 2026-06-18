import { File, Paths } from 'expo-file-system'
import { useLocalSearchParams, useRouter } from 'expo-router'
import { useCallback, useEffect, useRef, useState } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import {
  ActivityIndicator,
  Alert,
  AppState,
  type NativeScrollEvent,
  type NativeSyntheticEvent,
  Platform,
  StyleSheet,
  Text,
  TouchableOpacity,
  useWindowDimensions,
  View,
} from 'react-native'
import { Gesture, GestureDetector, GestureHandlerRootView } from 'react-native-gesture-handler'
import Animated, { useAnimatedStyle, useSharedValue, type AnimatedScrollView } from 'react-native-reanimated'
import { SafeAreaView } from 'react-native-safe-area-context'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import {
  useCreateHnotePage,
  useDeleteHnote,
  useDeleteHnotePage,
  useHnote,
  useHnotePages,
  useUploadPageDrawing,
} from '@/hooks/useHnotes'
import type { HnotePage } from '@/lib/api/types'
import type { PencilKitTool, PencilKitViewRef } from 'twozero-pencilkit'
import { PencilKitView } from 'twozero-pencilkit'

const COLORS = [
  { label: 'Black', hex: '#000000' },
  { label: 'Red', hex: '#E11D2E' },
  { label: 'Blue', hex: '#1D4ED8' },
  { label: 'Green', hex: '#15803D' },
]

const STROKE_WIDTHS = [
  { label: 'Thin', value: 2 },
  { label: 'Medium', value: 5 },
  { label: 'Thick', value: 10 },
]

const AUTOSAVE_DEBOUNCE_MS = 1500
// How close to the bottom of the continuous scroll (in px) before the next page
// is created automatically, so scrolling never visibly "hits a wall" at the end.
const OVERSCROLL_CREATE_PAGE_THRESHOLD = 80

// Fixed-size page rects sitting edge to edge, GoodNotes-style — sized purely from
// windowWidth (not measured layout), so newly appended pages never reflow/glitch.
const PAGE_ASPECT_RATIO = 8.5 / 11
const PAGE_MARGIN = 16
const PAGE_GAP = 24
const MIN_ZOOM = 1
const MAX_ZOOM = 4

function HnoteEditorContent() {
  const { id } = useLocalSearchParams<{ id: string }>()
  const router = useRouter()
  const { data: hnote, isLoading: hnoteLoading } = useHnote(id)
  const { data: pages, isLoading: pagesLoading } = useHnotePages(id)
  const createPage = useCreateHnotePage(id)
  const deletePage = useDeleteHnotePage(id)
  const uploadPageDrawing = useUploadPageDrawing(id)
  const deleteHnote = useDeleteHnote()
  const { width: windowWidth } = useWindowDimensions()

  const [tool, setTool] = useState<PencilKitTool>('pen')
  const [color, setColor] = useState(COLORS[0].hex)
  const [strokeWidth, setStrokeWidth] = useState(STROKE_WIDTHS[1].value)
  const [activePageId, setActivePageId] = useState<string | null>(null)
  const [activePageIndex, setActivePageIndex] = useState(0)
  const [savingPageIds, setSavingPageIds] = useState<Set<string>>(new Set())
  const [saveError, setSaveError] = useState<string | null>(null)

  const canvasRefs = useRef(new Map<string, PencilKitViewRef | null>())
  const loadedPageIds = useRef(new Set<string>())
  const saveTimers = useRef(new Map<string, ReturnType<typeof setTimeout>>())
  const scrollRef = useRef<AnimatedScrollView>(null)
  const requestedFirstPage = useRef(false)
  const creatingOverscrollPage = useRef(false)

  const pageWidth = windowWidth - PAGE_MARGIN * 2
  const pageHeight = pageWidth / PAGE_ASPECT_RATIO
  const pageStep = pageHeight + PAGE_GAP

  // One shared zoom/pan "camera" over the whole document — pinch and two-finger
  // drag scale/translate ALL pages together, like GoodNotes, rather than each
  // page separately. One-finger drag is left untouched for the ScrollView's own
  // native vertical scroll-between-pages.
  const scale = useSharedValue(1)
  const savedScale = useSharedValue(1)
  const translateX = useSharedValue(0)
  const translateY = useSharedValue(0)
  const savedTranslateX = useSharedValue(0)
  const savedTranslateY = useSharedValue(0)

  const pinchGesture = Gesture.Pinch().onUpdate((e) => {
    scale.value = Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, savedScale.value * e.scale))
  }).onEnd(() => {
    savedScale.value = scale.value
  })

  const panGesture = Gesture.Pan()
    .minPointers(2)
    .maxPointers(2)
    .onUpdate((e) => {
      translateX.value = savedTranslateX.value + e.translationX
      translateY.value = savedTranslateY.value + e.translationY
    })
    .onEnd(() => {
      savedTranslateX.value = translateX.value
      savedTranslateY.value = translateY.value
    })

  const cameraGesture = Gesture.Simultaneous(pinchGesture, panGesture)
  // ScrollView's native recognizers race pinch and usually win/cancel it, while
  // two-finger pan slips through. Link them explicitly so pinch can go ACTIVE.
  const scrollNative = Gesture.Native().simultaneousWithExternalGesture(cameraGesture)
  const viewportGesture = Gesture.Simultaneous(cameraGesture, scrollNative)

  const cameraStyle = useAnimatedStyle(() => ({
    transform: [
      { translateX: translateX.value },
      { translateY: translateY.value },
      { scale: scale.value },
    ],
  }))

  // A brand-new notebook has zero pages — give it one automatically.
  useEffect(() => {
    if (!pages || pages.length > 0 || requestedFirstPage.current) return
    requestedFirstPage.current = true
    createPage.mutate()
  }, [pages, createPage])

  // Default to the first page once the list loads.
  useEffect(() => {
    if (activePageId !== null || !pages || pages.length === 0) return
    setActivePageId(pages[0].id)
  }, [activePageId, pages])

  // Load each page's existing drawing into its own canvas once, when both the
  // page list and its canvas ref are available.
  useEffect(() => {
    if (!pages) return
    for (const page of pages) {
      if (!page.drawingUrl || loadedPageIds.current.has(page.id)) continue
      const ref = canvasRefs.current.get(page.id)
      if (!ref) continue
      loadedPageIds.current.add(page.id)
      ;(async () => {
        const dest = new File(Paths.cache, `hnote_${id}_page_${page.id}_load.bin`)
        try {
          // Manually decoding the response body byte-by-byte into a JS string
          // (the old approach) spikes JS-thread memory enough on iPad to get the
          // app jetsam-killed with no crash log. Downloading to disk and reading
          // back via the native base64() avoids holding the whole drawing in JS.
          await File.downloadFileAsync(page.drawingUrl!, dest, { idempotent: true })
          await ref.loadDrawing(await dest.base64())
        } catch (err) {
          console.warn('Failed to load page drawing', err)
          loadedPageIds.current.delete(page.id)
        } finally {
          if (dest.exists) dest.delete()
        }
      })()
    }
  })

  const savePage = useCallback(
    async (pageId: string) => {
      const ref = canvasRefs.current.get(pageId)
      if (!ref) return
      setSavingPageIds((prev) => new Set(prev).add(pageId))
      setSaveError(null)
      try {
        const [drawingBase64, previewBase64] = await Promise.all([
          ref.exportDrawing(),
          ref.exportPreview(2),
        ])

        // RN-style `{ uri, name, type }` FormData parts are rejected by this app's
        // fetch ("Unsupported FormDataPart implementation"), and converting a local
        // file to a Blob via fetch().blob() hits a separate RN limitation
        // ("Creating blobs from ArrayBuffer... are not supported"). expo-file-system's
        // `File` class implements Blob and can be appended to FormData directly.
        const drawingFile = new File(Paths.cache, `hnote_${id}_page_${pageId}_drawing.bin`)
        drawingFile.write(drawingBase64, { encoding: 'base64' })
        const previewFile = new File(Paths.cache, `hnote_${id}_page_${pageId}_preview.png`)
        previewFile.write(previewBase64, { encoding: 'base64' })

        const formData = new FormData()
        formData.append('drawing', drawingFile, 'drawing')
        formData.append('preview', previewFile, 'preview.png')

        await uploadPageDrawing.mutateAsync({ pageId, formData })
      } catch (err) {
        console.error('Auto-save failed', err)
        setSaveError('Save failed — will retry on next change')
      } finally {
        setSavingPageIds((prev) => {
          const next = new Set(prev)
          next.delete(pageId)
          return next
        })
      }
    },
    [id, uploadPageDrawing],
  )

  const scheduleSave = useCallback(
    (pageId: string) => {
      const existing = saveTimers.current.get(pageId)
      if (existing) clearTimeout(existing)
      const timer = setTimeout(() => {
        saveTimers.current.delete(pageId)
        savePage(pageId)
      }, AUTOSAVE_DEBOUNCE_MS)
      saveTimers.current.set(pageId, timer)
    },
    [savePage],
  )

  // Immediately save every page with a pending debounced save — used on unmount
  // and on backgrounding, since neither a dropped JS timer nor a suspended app
  // should be allowed to strand an unsaved stroke.
  const flushAllPendingSaves = useCallback(() => {
    for (const [pageId, timer] of saveTimers.current) {
      clearTimeout(timer)
      saveTimers.current.delete(pageId)
      savePage(pageId)
    }
  }, [savePage])

  // Flush any pending debounced saves on unmount so edits aren't lost on navigation.
  useEffect(() => {
    return () => flushAllPendingSaves()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  // Backgrounding the app (home button, app switcher, lock) does not unmount this
  // screen, and a pending setTimeout-based save is not guaranteed to fire once iOS
  // suspends the JS thread — flush immediately so we don't silently lose strokes.
  useEffect(() => {
    const subscription = AppState.addEventListener('change', (state) => {
      if (state === 'background' || state === 'inactive') flushAllPendingSaves()
    })
    return () => subscription.remove()
  }, [flushAllPendingSaves])

  // `scrollToNewPage` jumps to the new page (the explicit "+ Add Page" button) —
  // skipped when triggered by overscroll, since the user is already scrolling
  // there and forcing scrollToEnd mid-gesture is what made new pages feel glitchy.
  async function handleAddPage(scrollToNewPage: boolean) {
    const page = await createPage.mutateAsync()
    if (scrollToNewPage) {
      setTimeout(() => scrollRef.current?.scrollToEnd({ animated: true }), 100)
    }
    setActivePageId(page.id)
    setActivePageIndex((pages?.length ?? 0))
  }

  function handlePageScrollEnd(e: NativeSyntheticEvent<NativeScrollEvent>) {
    if (!pages || pages.length === 0) return
    const index = Math.min(
      pages.length - 1,
      Math.max(0, Math.round(e.nativeEvent.contentOffset.y / pageStep)),
    )
    const nextPageId = pages[index].id
    // Don't let a debounced save linger once its page is scrolled away from.
    if (activePageId && activePageId !== nextPageId) {
      const timer = saveTimers.current.get(activePageId)
      if (timer) {
        clearTimeout(timer)
        saveTimers.current.delete(activePageId)
        savePage(activePageId)
      }
    }
    setActivePageIndex(index)
    setActivePageId(nextPageId)
  }

  // Continuous-scroll notebooks shouldn't dead-end — nearing the bottom while
  // already on the last page silently appends a new one, same as GoodNotes.
  function handleScroll(e: NativeSyntheticEvent<NativeScrollEvent>) {
    if (!pages || pages.length === 0 || creatingOverscrollPage.current) return
    const { contentOffset, layoutMeasurement, contentSize } = e.nativeEvent
    const distanceFromBottom = contentSize.height - (contentOffset.y + layoutMeasurement.height)
    if (distanceFromBottom > OVERSCROLL_CREATE_PAGE_THRESHOLD) return
    creatingOverscrollPage.current = true
    handleAddPage(false).finally(() => {
      creatingOverscrollPage.current = false
    })
  }

  function handleDeletePage(pageId: string) {
    Alert.alert('Delete Page', 'Delete this page? This cannot be undone.', [
      { text: 'Cancel', style: 'cancel' },
      {
        text: 'Delete',
        style: 'destructive',
        onPress: () => {
          canvasRefs.current.delete(pageId)
          loadedPageIds.current.delete(pageId)
          deletePage.mutate(pageId)
        },
      },
    ])
  }

  function handleDeleteHnote() {
    Alert.alert('Delete Notebook', 'Delete this handwritten note? This cannot be undone.', [
      { text: 'Cancel', style: 'cancel' },
      {
        text: 'Delete',
        style: 'destructive',
        onPress: () => deleteHnote.mutate(id, { onSuccess: () => router.back() }),
      },
    ])
  }

  function activeRef(): PencilKitViewRef | null {
    if (!activePageId) return null
    return canvasRefs.current.get(activePageId) ?? null
  }

  if (hnoteLoading || pagesLoading) {
    return (
      <View style={styles.center}>
        <ActivityIndicator color="#737373" />
      </View>
    )
  }

  // PencilKit is iOS-only — on other platforms show a placeholder
  if (Platform.OS !== 'ios') {
    return (
      <View style={styles.center}>
        <Text style={styles.unsupportedText}>
          Handwritten notes can only be edited on iPadOS.
        </Text>
      </View>
    )
  }

  const isSaving = savingPageIds.size > 0

  return (
    <GestureHandlerRootView style={styles.container}>
      <SafeAreaView style={styles.container} edges={['bottom']}>
        <View style={styles.toolbar}>
          <View style={styles.toolbarRow}>
            <Text style={styles.toolbarTitle} numberOfLines={1}>
              {hnote?.title ?? 'Untitled'}
            </Text>
            {pages && pages.length > 0 && (
              <Text style={styles.pageIndicator}>
                Page {activePageIndex + 1} of {pages.length}
              </Text>
            )}
            <Text style={[styles.savingText, saveError && styles.saveErrorText]}>
              {saveError ?? (isSaving ? 'Saving…' : 'Saved')}
            </Text>
            <TouchableOpacity style={styles.deleteBtn} onPress={handleDeleteHnote}>
              <Text style={styles.deleteBtnText}>Delete</Text>
            </TouchableOpacity>
          </View>

          <View style={styles.toolbarRow}>
            <View style={styles.toolGroup}>
              {(['pen', 'eraser', 'lasso'] as PencilKitTool[]).map((t) => (
                <TouchableOpacity
                  key={t}
                  style={[styles.toolBtn, tool === t && styles.toolBtnActive]}
                  onPress={() => setTool(t)}
                >
                  <Text style={[styles.toolBtnText, tool === t && styles.toolBtnTextActive]}>
                    {t === 'pen' ? '✏️ Pen' : t === 'eraser' ? '⌫ Eraser' : '◯ Lasso'}
                  </Text>
                </TouchableOpacity>
              ))}
            </View>

            <View style={styles.toolGroup}>
              {COLORS.map((c) => (
                <TouchableOpacity
                  key={c.hex}
                  onPress={() => setColor(c.hex)}
                  style={[
                    styles.colorSwatch,
                    { backgroundColor: c.hex },
                    color === c.hex && styles.colorSwatchActive,
                  ]}
                />
              ))}
            </View>

            <View style={styles.toolGroup}>
              {STROKE_WIDTHS.map((w) => (
                <TouchableOpacity
                  key={w.value}
                  style={[styles.widthBtn, strokeWidth === w.value && styles.toolBtnActive]}
                  onPress={() => setStrokeWidth(w.value)}
                >
                  <View style={[styles.widthDot, { width: w.value + 4, height: w.value + 4 }]} />
                </TouchableOpacity>
              ))}
            </View>

            <View style={styles.toolGroup}>
              <TouchableOpacity style={styles.toolBtn} onPress={() => activeRef()?.undo()}>
                <Text style={styles.toolBtnText}>↩ Undo</Text>
              </TouchableOpacity>
              <TouchableOpacity style={styles.toolBtn} onPress={() => activeRef()?.redo()}>
                <Text style={styles.toolBtnText}>↪ Redo</Text>
              </TouchableOpacity>
            </View>

            <TouchableOpacity style={styles.addPageBtn} onPress={() => handleAddPage(true)}>
              <Text style={styles.addPageBtnText}>+ Add Page</Text>
            </TouchableOpacity>
          </View>
        </View>

        <GestureDetector gesture={viewportGesture}>
          <Animated.ScrollView
            ref={scrollRef}
            style={styles.pagesScroll}
            showsVerticalScrollIndicator={false}
            pinchGestureEnabled={false}
            scrollEventThrottle={16}
            onScroll={handleScroll}
            onMomentumScrollEnd={handlePageScrollEnd}
          >
            {/* Fixed-size page rects sitting edge to edge in one continuous scroll.
                The whole stack zooms/pans together as a single camera via
                cameraGesture — pinch/2-finger-drag never touches page boundaries or
                content, only the viewport, matching GoodNotes. */}
            <Animated.View style={cameraStyle}>
              {(pages ?? []).map((page: HnotePage) => (
                <View key={page.id} style={[styles.slide, { width: windowWidth }]}>
                  <TouchableOpacity
                    activeOpacity={1}
                    style={[styles.page, { width: pageWidth, height: pageHeight }]}
                    onLongPress={() => handleDeletePage(page.id)}
                  >
                    <PencilKitView
                      ref={(r) => {
                        canvasRefs.current.set(page.id, r)
                      }}
                      tool={tool}
                      color={color}
                      strokeWidth={strokeWidth}
                      onDrawingChanged={() => scheduleSave(page.id)}
                      style={styles.canvas}
                    />
                  </TouchableOpacity>
                </View>
              ))}
            </Animated.View>
          </Animated.ScrollView>
        </GestureDetector>
      </SafeAreaView>
    </GestureHandlerRootView>
  )
}

export default function HnoteEditorScreen() {
  return (
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
      <HnoteEditorContent />
    </ErrorBoundary>
  )
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#171717' },
  center: { flex: 1, alignItems: 'center', justifyContent: 'center', backgroundColor: '#0a0a0a' },
  unsupportedText: { fontSize: 14, color: '#737373', textAlign: 'center', paddingHorizontal: 24 },
  toolbar: {
    backgroundColor: '#0a0a0a',
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
    paddingHorizontal: 12,
    paddingVertical: 8,
    gap: 8,
  },
  toolbarRow: { flexDirection: 'row', alignItems: 'center', gap: 10 },
  toolbarTitle: { fontSize: 14, color: '#d4d4d4', flex: 1 },
  pageIndicator: { fontSize: 12, color: '#737373' },
  savingText: { fontSize: 12, color: '#737373' },
  saveErrorText: { color: '#f87171' },
  toolGroup: { flexDirection: 'row', gap: 6, alignItems: 'center' },
  toolBtn: {
    paddingHorizontal: 10,
    paddingVertical: 6,
    borderRadius: 6,
    backgroundColor: '#262626',
  },
  toolBtnActive: { backgroundColor: '#1d4ed8' },
  toolBtnText: { fontSize: 12, color: '#d4d4d4' },
  toolBtnTextActive: { color: '#ffffff', fontWeight: '600' },
  colorSwatch: {
    width: 22,
    height: 22,
    borderRadius: 11,
    borderWidth: 2,
    borderColor: 'transparent',
  },
  colorSwatchActive: { borderColor: '#ffffff' },
  widthBtn: {
    width: 28,
    height: 28,
    borderRadius: 6,
    backgroundColor: '#262626',
    alignItems: 'center',
    justifyContent: 'center',
  },
  widthDot: { borderRadius: 999, backgroundColor: '#d4d4d4' },
  addPageBtn: {
    paddingHorizontal: 12,
    paddingVertical: 6,
    borderRadius: 6,
    backgroundColor: '#1d4ed8',
    marginLeft: 'auto',
  },
  addPageBtnText: { fontSize: 12, color: '#ffffff', fontWeight: '600' },
  deleteBtn: {
    paddingHorizontal: 8,
    paddingVertical: 4,
    borderRadius: 6,
    backgroundColor: '#1a0000',
  },
  deleteBtnText: { fontSize: 12, color: '#f87171' },
  pagesScroll: { flex: 1, backgroundColor: '#171717' },
  slide: {
    alignItems: 'center',
    backgroundColor: '#171717',
    paddingTop: PAGE_GAP / 2,
    paddingBottom: PAGE_GAP / 2,
  },
  page: {
    backgroundColor: '#ffffff',
    borderRadius: 4,
    overflow: 'hidden',
    shadowColor: '#000',
    shadowOffset: { width: 0, height: 2 },
    shadowOpacity: 0.3,
    shadowRadius: 6,
  },
  canvas: { flex: 1 },
})
