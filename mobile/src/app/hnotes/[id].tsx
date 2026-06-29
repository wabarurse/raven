import * as DocumentPicker from 'expo-document-picker'
import { File, Paths } from 'expo-file-system'
import { Stack, useLocalSearchParams } from 'expo-router'
import * as ImagePicker from 'expo-image-picker'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import {
  ActivityIndicator,
  Alert,
  AppState,
  Platform,
  StyleSheet,
  Text,
  TextInput,
  TouchableOpacity,
  View,
} from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { LinkPicker } from '@/components/LinkPicker'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import {
  useAddPageImage,
  useCreateHnotePage,
  useDeleteHnotePage,
  useHnote,
  useHnotePages,
  useImportPdf,
  useUpdateHnote,
  useUpdatePageImage,
  useUploadPageDrawing,
} from '@/hooks/useHnotes'
import type { HnoteGroundTool, HnoteGroundViewRef } from 'twozero-pencilkit'
import { HnoteGroundView } from 'twozero-pencilkit'

// Default placement for a freshly-added image layer: 40% of the page's width,
// centered, with height derived from the picked image's own aspect ratio so it
// doesn't appear stretched.
const DEFAULT_IMAGE_WIDTH_FRACTION = 0.4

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

// Page geometry — the single source of truth, forwarded to the native Ground
// view as props rather than used for RN-side layout (Ground owns rendering).
const PAGE_ASPECT_RATIO = 8.5 / 11
const PAGE_MARGIN = 16
const PAGE_GAP = 24
// Page width as a fraction of screen width: 50%–500%.
const MIN_ZOOM = 0.5
const MAX_ZOOM = 5.0

function HnoteEditorContent() {
  const { id } = useLocalSearchParams<{ id: string }>()
  const { data: hnote, isLoading: hnoteLoading } = useHnote(id)
  const { data: pages, isLoading: pagesLoading } = useHnotePages(id)
  const createPage = useCreateHnotePage(id)
  const deletePage = useDeleteHnotePage(id)
  const uploadPageDrawing = useUploadPageDrawing(id)
  const updateHnote = useUpdateHnote()
  const importPdf = useImportPdf(id)

  const [tool, setTool] = useState<HnoteGroundTool>('pen')
  const [color, setColor] = useState(COLORS[0].hex)
  const [strokeWidth, setStrokeWidth] = useState(STROKE_WIDTHS[1].value)
  const [activePageId, setActivePageId] = useState<string | null>(null)
  const [activePageIndex, setActivePageIndex] = useState(0)
  const addPageImage = useAddPageImage(id, activePageId ?? '')
  const updatePageImage = useUpdatePageImage(id, activePageId ?? '')
  const [savingPageIds, setSavingPageIds] = useState<Set<string>>(new Set())
  const [saveError, setSaveError] = useState<string | null>(null)
  const [isEditingTitle, setIsEditingTitle] = useState(false)
  const [titleDraft, setTitleDraft] = useState('')
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)

  function commitTitle() {
    setIsEditingTitle(false)
    updateHnote.mutate({ id, body: { title: titleDraft.trim() || null } })
  }

  const groundRef = useRef<HnoteGroundViewRef>(null)
  const loadedPageIds = useRef(new Set<string>())
  const saveTimers = useRef(new Map<string, ReturnType<typeof setTimeout>>())
  const requestedFirstPage = useRef(false)
  const creatingOverscrollPage = useRef(false)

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

  // Load each page's existing drawing into the native Ground view once, when
  // both the page list and the Ground ref are available.
  useEffect(() => {
    if (!pages) return
    for (const page of pages) {
      if (!page.drawingUrl || loadedPageIds.current.has(page.id)) continue
      const ground = groundRef.current
      if (!ground) continue
      loadedPageIds.current.add(page.id)
      ;(async () => {
        const dest = new File(Paths.cache, `hnote_${id}_page_${page.id}_load.bin`)
        try {
          // Manually decoding the response body byte-by-byte into a JS string
          // (the old approach) spikes JS-thread memory enough on iPad to get the
          // app jetsam-killed with no crash log. Downloading to disk and reading
          // back via the native base64() avoids holding the whole drawing in JS.
          await File.downloadFileAsync(page.drawingUrl!, dest, { idempotent: true })
          await ground.loadDrawing(page.id, await dest.base64())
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
      const ground = groundRef.current
      if (!ground) return
      setSavingPageIds((prev) => new Set(prev).add(pageId))
      setSaveError(null)
      try {
        const [drawingBase64, previewBase64] = await Promise.all([
          ground.exportDrawing(pageId),
          ground.exportPreview(pageId, 2),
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

  function handleActivePageChange(index: number) {
    if (!pages || pages.length === 0) return
    const nextPageId = pages[index]?.id
    if (!nextPageId) return
    // Don't let a debounced save linger once its page is no longer active.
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

  function triggerOverscrollCreatePage() {
    if (!pages || pages.length === 0 || creatingOverscrollPage.current) return
    creatingOverscrollPage.current = true
    const newIndex = pages.length
    createPage
      .mutateAsync()
      .then((page) => {
        setActivePageId(page.id)
        setActivePageIndex(newIndex)
      })
      .finally(() => {
        creatingOverscrollPage.current = false
      })
  }

  async function handleImportPdf() {
    const result = await DocumentPicker.getDocumentAsync({
      type: 'application/pdf',
      copyToCacheDirectory: true,
    })
    if (result.canceled || result.assets.length === 0) return
    const asset = result.assets[0]

    const formData = new FormData()
    formData.append('pdf', new File(asset.uri), asset.name)
    try {
      await importPdf.mutateAsync(formData)
    } catch (err) {
      console.error('PDF import failed', err)
      Alert.alert('Import failed', 'Could not import this PDF.')
    }
  }

  async function handleAddImage() {
    if (!activePageId) return

    const permission = await ImagePicker.requestMediaLibraryPermissionsAsync()
    if (!permission.granted) {
      Alert.alert('Photos access needed', 'Allow access to Photos to add an image to this page.')
      return
    }

    const result = await ImagePicker.launchImageLibraryAsync({
      mediaTypes: ['images'],
      quality: 1,
    })
    if (result.canceled || result.assets.length === 0) return
    const asset = result.assets[0]

    const width = DEFAULT_IMAGE_WIDTH_FRACTION
    // Convert the image's pixel aspect ratio into the page's normalized
    // width/height fraction space, which isn't 1:1 since the page itself
    // isn't square (PAGE_ASPECT_RATIO = pageWidthPx / pageHeightPx).
    // ImagePicker's result already includes the asset's pixel dimensions, so
    // no separate Image.getSize round-trip is needed.
    const height = width * PAGE_ASPECT_RATIO * (asset.height / asset.width)
    const x = 0.5 - width / 2
    const y = 0.5 - height / 2

    const formData = new FormData()
    formData.append('image', new File(asset.uri), asset.fileName ?? 'image.jpg')
    formData.append('x', String(x))
    formData.append('y', String(y))
    formData.append('width', String(width))
    formData.append('height', String(height))

    try {
      await addPageImage.mutateAsync(formData)
    } catch (err) {
      console.error('Add image failed', err)
      Alert.alert('Add image failed', 'Could not add this image.')
    }
  }

  function handleImageTransformChanged(event: {
    nativeEvent: {
      imageId: string
      x: number
      y: number
      width: number
      height: number
      rotation: number
    }
  }) {
    const { imageId, x, y, width, height, rotation } = event.nativeEvent
    updatePageImage.mutate({ imageId, body: { x, y, width, height, rotation } })
  }

  function handleDeletePage(pageId: string) {
    Alert.alert('Delete Page', 'Delete this page? This cannot be undone.', [
      { text: 'Cancel', style: 'cancel' },
      {
        text: 'Delete',
        style: 'destructive',
        onPress: () => {
          loadedPageIds.current.delete(pageId)
          deletePage.mutate(pageId)
        },
      },
    ])
  }

  // Stable identity across unrelated re-renders (opening the link picker,
  // editing the title, switching tools) — a fresh array/object here on every
  // render forces the native Ground view to redo a full Auto Layout
  // constraint rebuild for every page even though nothing page-related changed.
  const groundPages = useMemo(
    () =>
      (pages ?? []).map((p) => ({
        id: p.id,
        drawingUrl: p.drawingUrl,
        backgroundUrl: p.backgroundUrl,
        images: p.images,
      })),
    [pages],
  )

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
    <SafeAreaView style={styles.container} edges={['bottom']}>
      <Stack.Screen
        options={{
          headerTitle: () =>
            isEditingTitle ? (
              <TextInput
                style={styles.headerTitleInput}
                value={titleDraft}
                onChangeText={setTitleDraft}
                onBlur={commitTitle}
                onSubmitEditing={commitTitle}
                autoFocus
                placeholder="Untitled"
                placeholderTextColor="#525252"
              />
            ) : (
              <TouchableOpacity
                onPress={() => {
                  setTitleDraft(hnote?.title ?? '')
                  setIsEditingTitle(true)
                }}
              >
                <Text style={styles.headerTitleText} numberOfLines={1}>
                  {hnote?.title ?? 'Untitled'}
                </Text>
              </TouchableOpacity>
            ),
        }}
      />
      <View style={styles.toolbar}>
        <View style={styles.toolbarRow}>
          {pages && pages.length > 0 && (
            <Text style={styles.pageIndicator}>
              Page {activePageIndex + 1} of {pages.length}
            </Text>
          )}
          <Text style={[styles.savingText, saveError && styles.saveErrorText]}>
            {saveError ?? (isSaving ? 'Saving…' : 'Saved')}
          </Text>
          <TouchableOpacity onPress={() => setLinkPickerOpen(true)} style={styles.linkButton}>
            <Text style={styles.linkButtonText}>Link...</Text>
          </TouchableOpacity>
        </View>

        <View style={styles.toolbarRow}>
          <View style={styles.toolGroup}>
            {(['pen', 'eraser', 'lasso'] as HnoteGroundTool[]).map((t) => (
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
            <TouchableOpacity
              style={styles.toolBtn}
              onPress={() => activePageId && groundRef.current?.undo(activePageId)}
            >
              <Text style={styles.toolBtnText}>↩ Undo</Text>
            </TouchableOpacity>
            <TouchableOpacity
              style={styles.toolBtn}
              onPress={() => activePageId && groundRef.current?.redo(activePageId)}
            >
              <Text style={styles.toolBtnText}>↪ Redo</Text>
            </TouchableOpacity>
          </View>

          <View style={styles.toolGroup}>
            <TouchableOpacity style={styles.toolBtn} onPress={handleImportPdf}>
              <Text style={styles.toolBtnText}>📄 Import PDF</Text>
            </TouchableOpacity>
            <TouchableOpacity style={styles.toolBtn} onPress={handleAddImage}>
              <Text style={styles.toolBtnText}>🖼 Add Image</Text>
            </TouchableOpacity>
          </View>
        </View>
      </View>

      {linkPickerOpen && id && (
        <LinkPicker entityType="hnote" entityId={id} onClose={() => setLinkPickerOpen(false)} />
      )}

      <HnoteGroundView
        ref={groundRef}
        pages={groundPages}
        tool={tool}
        color={color}
        strokeWidth={strokeWidth}
        minZoom={MIN_ZOOM}
        maxZoom={MAX_ZOOM}
        pageAspectRatio={PAGE_ASPECT_RATIO}
        pageMargin={PAGE_MARGIN}
        pageGap={PAGE_GAP}
        onDrawingChanged={(e) => scheduleSave(e.nativeEvent.pageId)}
        onActivePageChange={(e) => handleActivePageChange(e.nativeEvent.index)}
        onRequestCreatePage={triggerOverscrollCreatePage}
        onPageLongPress={(e) => handleDeletePage(e.nativeEvent.pageId)}
        onImageTransformChanged={handleImageTransformChanged}
        style={styles.groundContainer}
      />
    </SafeAreaView>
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
  headerTitleText: { fontSize: 17, fontWeight: '600', color: '#e5e5e5' },
  headerTitleInput: {
    fontSize: 17,
    fontWeight: '600',
    color: '#e5e5e5',
    minWidth: 120,
    padding: 0,
  },
  pageIndicator: { fontSize: 12, color: '#737373', flex: 1 },
  savingText: { fontSize: 12, color: '#737373' },
  saveErrorText: { color: '#f87171' },
  linkButton: {
    paddingHorizontal: 10,
    paddingVertical: 4,
    borderRadius: 8,
    backgroundColor: '#262626',
  },
  linkButtonText: { fontSize: 12, color: '#d4d4d4', fontWeight: '500' },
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
  groundContainer: { flex: 1 },
})
