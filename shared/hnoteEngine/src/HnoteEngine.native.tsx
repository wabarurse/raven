import * as DocumentPicker from 'expo-document-picker'
import { Directory, File, Paths } from 'expo-file-system'
import { Stack } from 'expo-router'
import * as ImagePicker from 'expo-image-picker'
import * as Sharing from 'expo-sharing'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import {
  ActionSheetIOS,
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
// Explicitly the .native hooks: this file is mobile-only, and the platform-
// split './hooks/useHnotes' would typecheck against the desktop (server-REST)
// signatures even though Metro serves the local-first variants.
import {
  useAddPageImage,
  useCreateHnotePage,
  useDeleteHnotePage,
  useDeletePageImage,
  useHnote,
  useHnotePages,
  useImportPdf,
  useSetPageTemplate,
  useUpdateHnote,
  useUpdatePageImage,
  useUploadPageDrawing,
} from './hooks/useHnotes.native'
import type { HnoteGroundTool, HnoteGroundViewRef } from './HnoteGroundView'
import { HnoteGroundView } from './HnoteGroundView'
import { pencilkitModule } from './nativeModule'
import { PageManagerModal, sharePagesAsPdf } from './pageManager/PageManagerModal'
import {
  COLORS,
  DEFAULT_IMAGE_WIDTH_FRACTION,
  LOCAL_SAVE_DEBOUNCE_MS,
  MAX_ZOOM,
  MIN_ZOOM,
  PAGE_ASPECT_RATIO,
  PAGE_GAP,
  PAGE_MARGIN,
  PAGE_TEMPLATES,
  PDF_IMPORT_DPI,
  STROKE_WIDTHS,
} from './constants'
import type { HnoteEngineProps } from './types'

export function HnoteEngine({ hnoteId, renderLinkPicker }: HnoteEngineProps) {
  const { data: hnote, isLoading: hnoteLoading } = useHnote(hnoteId)
  const { data: pages, isLoading: pagesLoading } = useHnotePages(hnoteId)
  const createPage = useCreateHnotePage(hnoteId)
  const deletePage = useDeleteHnotePage(hnoteId)
  const uploadPageDrawing = useUploadPageDrawing(hnoteId)
  const updateHnote = useUpdateHnote()
  const importPdf = useImportPdf(hnoteId)
  const setPageTemplate = useSetPageTemplate(hnoteId)

  const [tool, setTool] = useState<HnoteGroundTool>('pen')
  const [color, setColor] = useState(COLORS[0].hex)
  const [strokeWidth, setStrokeWidth] = useState(STROKE_WIDTHS[1].value)
  const [activePageId, setActivePageId] = useState<string | null>(null)
  const [activePageIndex, setActivePageIndex] = useState(0)
  const addPageImage = useAddPageImage(hnoteId)
  const updatePageImage = useUpdatePageImage(hnoteId, activePageId ?? '')
  // The delete event carries its own pageId; the local mutation only needs
  // the imageId (hnoteId is just the invalidation key).
  const deletePageImage = useDeletePageImage(hnoteId, '')
  const [savingPageIds, setSavingPageIds] = useState<Set<string>>(new Set())
  const [saveError, setSaveError] = useState<string | null>(null)
  const [isEditingTitle, setIsEditingTitle] = useState(false)
  const [titleDraft, setTitleDraft] = useState('')
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)
  const [pageManagerOpen, setPageManagerOpen] = useState(false)
  const [exportingPdf, setExportingPdf] = useState(false)

  function commitTitle() {
    setIsEditingTitle(false)
    updateHnote.mutate({ id: hnoteId, body: { title: titleDraft.trim() || null } })
  }

  const groundRef = useRef<HnoteGroundViewRef>(null)
  const saveTimers = useRef(new Map<string, ReturnType<typeof setTimeout>>())
  const requestedFirstPage = useRef(false)
  const creatingOverscrollPage = useRef(false)

  // A brand-new notebook has zero pages — give it one automatically.
  useEffect(() => {
    if (!pages || pages.length > 0 || requestedFirstPage.current) return
    requestedFirstPage.current = true
    createPage.mutate('blank')
  }, [pages, createPage])

  // Default to the first page once the list loads.
  useEffect(() => {
    if (activePageId !== null || !pages || pages.length === 0) return
    setActivePageId(pages[0].id)
  }, [activePageId, pages])

  // Each page's saved drawing is now loaded and rendered NATIVELY as part of the
  // `pages` prop (`drawingUrl` → `HnotePageView.setDrawingUrl`), so strokes are
  // on screen the instant the page paints. The old imperative
  // `ground.loadDrawingFromFile(...)` pre-load loop raced native page-view
  // creation (rejected until `setPages` had built the view, then retried), so
  // the drawing only landed after a later relayout — often the first touch.

  const savePage = useCallback(
    async (pageId: string) => {
      const ground = groundRef.current
      if (!ground) return
      setSavingPageIds((prev) => new Set(prev).add(pageId))
      setSaveError(null)
      try {
        // Native exports straight to temp files; the repo then moves them into
        // the blob store. No blob bytes ever cross the RN bridge.
        const drawingTmp = new File(Paths.cache, `hnote_${hnoteId}_page_${pageId}_drawing.bin`)
        const previewTmp = new File(Paths.cache, `hnote_${hnoteId}_page_${pageId}_preview.png`)
        await Promise.all([
          ground.exportDrawingToFile(pageId, drawingTmp.uri),
          ground.exportPreviewToFile(pageId, 2, previewTmp.uri),
        ])
        await uploadPageDrawing.mutateAsync({
          pageId,
          drawingTmpUri: drawingTmp.uri,
          previewTmpUri: previewTmp.uri,
        })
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
    [hnoteId, uploadPageDrawing],
  )

  const scheduleSave = useCallback(
    (pageId: string) => {
      const existing = saveTimers.current.get(pageId)
      if (existing) clearTimeout(existing)
      const timer = setTimeout(() => {
        saveTimers.current.delete(pageId)
        savePage(pageId)
      }, LOCAL_SAVE_DEBOUNCE_MS)
      saveTimers.current.set(pageId, timer)
    },
    [savePage],
  )

  const flushAllPendingSaves = useCallback(() => {
    for (const [pageId, timer] of saveTimers.current) {
      clearTimeout(timer)
      saveTimers.current.delete(pageId)
      savePage(pageId)
    }
  }, [savePage])

  // Flush pending saves on unmount so edits aren't lost on navigation.
  useEffect(() => {
    return () => flushAllPendingSaves()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  // Backgrounding (home button, app switcher, lock) does not unmount this screen;
  // flush immediately so pending debounced saves don't get silently lost.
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
    // Flush any pending save for the page we're leaving.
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
    const template = pages.find((p) => p.id === activePageId)?.template ?? 'blank'
    createPage
      .mutateAsync(template)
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

    // Rasterized fully on-device (PDFKit) — import works offline.
    const outputDir = new Directory(Paths.cache, `hnote_${hnoteId}_pdf_import_${Date.now()}`)
    try {
      const { pagePaths } = await pencilkitModule().rasterizePdf(
        asset.uri,
        outputDir.uri,
        PDF_IMPORT_DPI,
      )
      await importPdf.mutateAsync(pagePaths)
    } catch (err) {
      console.error('PDF import failed', err)
      Alert.alert('Import failed', 'Could not import this PDF.')
    } finally {
      if (outputDir.exists) outputDir.delete()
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
    // Convert image pixel aspect ratio into normalized page coordinates.
    const height = width * PAGE_ASPECT_RATIO * (asset.height / asset.width)
    const x = 0.5 - width / 2
    const y = 0.5 - height / 2

    try {
      await addPageImage.mutateAsync({ pageId: activePageId, srcUri: asset.uri, x, y, width, height })
    } catch (err) {
      console.error('Add image failed', err)
      Alert.alert('Add image failed', 'Could not add this image.')
    }
  }

  async function handlePasteImage(event: {
    nativeEvent: { pageId: string; path: string; aspectRatio: number; x: number; y: number }
  }) {
    const { pageId, path, aspectRatio, x, y } = event.nativeEvent
    const width = DEFAULT_IMAGE_WIDTH_FRACTION
    const height = width * PAGE_ASPECT_RATIO * aspectRatio
    try {
      await addPageImage.mutateAsync({
        pageId,
        srcUri: path,
        x: x - width / 2,
        y: y - height / 2,
        width,
        height,
      })
    } catch (err) {
      console.error('Paste image failed', err)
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

  async function handleExportPdf() {
    if (!pages || pages.length === 0 || exportingPdf) return
    setExportingPdf(true)
    try {
      // Previews are what the PDF renders — persist any pending edits first.
      flushAllPendingSaves()
      await sharePagesAsPdf(pages, `${hnote?.title ?? 'hnote'}_${hnoteId}.pdf`)
    } catch (err) {
      console.warn('Export PDF failed', err)
      Alert.alert('Export failed', 'Could not export this document.')
    } finally {
      setExportingPdf(false)
    }
  }

  async function handleSelectionScreenshot(path: string) {
    try {
      await Sharing.shareAsync(path, { mimeType: 'image/png' })
    } catch (err) {
      console.warn('Share selection screenshot failed', err)
    } finally {
      const file = new File(path)
      if (file.exists) file.delete()
    }
  }

  function handleDeletePage(pageId: string) {
    Alert.alert('Delete Page', 'Delete this page? This cannot be undone.', [
      { text: 'Cancel', style: 'cancel' },
      {
        text: 'Delete',
        style: 'destructive',
        onPress: () => {
          deletePage.mutate(pageId)
        },
      },
    ])
  }

  function handlePickTemplate() {
    if (!activePageId) return
    const labels = PAGE_TEMPLATES.map((t) => t.label)
    const options = [...labels, 'Cancel']
    ActionSheetIOS.showActionSheetWithOptions(
      { options, cancelButtonIndex: options.length - 1, title: 'Page Template' },
      (buttonIndex) => {
        const tpl = PAGE_TEMPLATES[buttonIndex]
        if (tpl) setPageTemplate.mutate({ pageId: activePageId, template: tpl.value })
      },
    )
  }

  // Stable identity — avoids redundant native Auto Layout constraint rebuilds
  // when unrelated state (title edit, link picker, tool selection) changes.
  const groundPages = useMemo(
    () =>
      (pages ?? []).map((p) => ({
        id: p.id,
        drawingUrl: p.drawingUrl,
        backgroundUrl: p.backgroundUrl,
        template: p.template,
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
          {renderLinkPicker && (
            <TouchableOpacity onPress={() => setLinkPickerOpen(true)} style={styles.linkButton}>
              <Text style={styles.linkButtonText}>Link...</Text>
            </TouchableOpacity>
          )}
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
            <TouchableOpacity style={styles.toolBtn} onPress={handlePickTemplate}>
              <Text style={styles.toolBtnText}>▦ Template</Text>
            </TouchableOpacity>
            <TouchableOpacity style={styles.toolBtn} onPress={() => setPageManagerOpen(true)}>
              <Text style={styles.toolBtnText}>▦ Pages</Text>
            </TouchableOpacity>
            <TouchableOpacity style={styles.toolBtn} onPress={handleExportPdf} disabled={exportingPdf}>
              <Text style={styles.toolBtnText}>{exportingPdf ? 'Exporting…' : '⇪ Export PDF'}</Text>
            </TouchableOpacity>
          </View>
        </View>
      </View>

      <PageManagerModal
        hnoteId={hnoteId}
        pages={pages ?? []}
        activePageTemplate={pages?.find((p) => p.id === activePageId)?.template ?? 'blank'}
        visible={pageManagerOpen}
        onClose={() => setPageManagerOpen(false)}
        onJumpToPage={(index) => groundRef.current?.scrollToPage(index)}
      />

      {linkPickerOpen && renderLinkPicker && (
        renderLinkPicker({ entityId: hnoteId, onClose: () => setLinkPickerOpen(false) })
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
        onRequestPenTool={() => setTool('pen')}
        onPageLongPress={(e) => handleDeletePage(e.nativeEvent.pageId)}
        onImageTransformChanged={handleImageTransformChanged}
        onSelectionScreenshot={(e) => handleSelectionScreenshot(e.nativeEvent.path)}
        onImageDeleteRequested={(e) => deletePageImage.mutate(e.nativeEvent.imageId)}
        onPasteImage={handlePasteImage}
        style={styles.groundContainer}
      />
    </SafeAreaView>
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
