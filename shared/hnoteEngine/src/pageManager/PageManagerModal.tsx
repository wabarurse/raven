import { useQueryClient } from '@tanstack/react-query'
import { File, Paths } from 'expo-file-system'
import * as Sharing from 'expo-sharing'
import { useRef, useState } from 'react'
import {
  ActionSheetIOS,
  Alert,
  FlatList,
  Image,
  Modal,
  PanResponder,
  StyleSheet,
  Text,
  TouchableOpacity,
  View,
} from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { hnoteKeys, useHnotes } from '../hooks/useHnotes.native'
import * as repo from '../local/repo'
import { pencilkitModule } from '../nativeModule'
import { PAGE_ASPECT_RATIO, PAGE_TEMPLATES } from '../constants'
import type { Hnote, HnotePage } from '../types'

/**
 * Page overview / manager (mobile only): thumbnail grid of a document's
 * pages. Tap to jump to a page; "Select" enables multi-select with
 * add / duplicate / move-to-document / export-to-PDF / delete. All writes go
 * through the local repo — dirty flags make them sync-eligible automatically.
 */

/** file:// URI stripped of its ?v= cache-buster, for handing to native code. */
function rawPath(url: string | null): string {
  return url ? url.split('?')[0] : ''
}

/**
 * Renders a page's procedural template (blank/dark/grid/lined) as the thumbnail
 * backdrop for a page that has no preview PNG yet (brand-new, never drawn on).
 * Once the page is drawn on + autosaved, its preview PNG is a full composite
 * (template + ink) and is shown instead — so this only fills the empty state.
 */
function TemplateThumb({ template, style }: { template: string; style: any }) {
  if (template === 'dark') {
    return <View style={[style, { backgroundColor: '#1c1c1e' }]} />
  }
  if (template === 'grid' || template === 'lined') {
    const line = { position: 'absolute' as const, backgroundColor: 'rgba(0,0,0,0.16)' }
    return (
      <View style={[style, { backgroundColor: '#ffffff' }]}>
        {Array.from({ length: 7 }).map((_, i) => (
          <View
            key={`h${i}`}
            style={{ ...line, left: 0, right: 0, top: `${(i + 1) * 12.5}%`, height: 1 }}
          />
        ))}
        {template === 'grid' &&
          Array.from({ length: 5 }).map((_, i) => (
            <View
              key={`v${i}`}
              style={{ ...line, top: 0, bottom: 0, left: `${(i + 1) * 16.6}%`, width: 1 }}
            />
          ))}
      </View>
    )
  }
  return <View style={[style, { backgroundColor: '#ffffff' }]} />
}

export async function sharePagesAsPdf(pages: HnotePage[], filename: string): Promise<void> {
  const sorted = [...pages].sort((a, b) => a.position - b.position)
  const outFile = new File(Paths.cache, filename)
  try {
    const uri = await pencilkitModule().exportPagesToPdf(
      sorted.map((p) => ({
        previewPath: rawPath(p.previewUrl),
        backgroundPath: rawPath(p.backgroundUrl),
      })),
      outFile.uri,
    )
    await Sharing.shareAsync(uri, { mimeType: 'application/pdf' })
  } finally {
    if (outFile.exists) outFile.delete()
  }
}

export function PageManagerModal({
  hnoteId,
  pages,
  activePageTemplate = 'blank',
  visible,
  onClose,
  onJumpToPage,
}: {
  hnoteId: string
  pages: HnotePage[]
  /** Template of the page currently in view — the default for "+ Add". */
  activePageTemplate?: string
  visible: boolean
  onClose: () => void
  onJumpToPage: (index: number) => void
}) {
  const qc = useQueryClient()
  const { data: hnotes = [] } = useHnotes()
  const [selecting, setSelecting] = useState(false)
  const [selectedIds, setSelectedIds] = useState<Set<string>>(new Set())
  const [movePickerOpen, setMovePickerOpen] = useState(false)
  const [exporting, setExporting] = useState(false)

  // --- Drag-to-select across the thumbnail grid ---------------------------
  // `selectingRef` keeps the PanResponder's (once-created) closures reading the
  // live Select-mode flag; `cellRects` caches each thumb's on-screen window rect
  // (populated on layout + re-measured on scroll) for finger hit-testing.
  const selectingRef = useRef(selecting)
  selectingRef.current = selecting
  const cellRefs = useRef<Map<string, View>>(new Map())
  const cellRects = useRef<Map<string, { x: number; y: number; w: number; h: number }>>(new Map())
  const dragVisited = useRef<Set<string>>(new Set())

  function measureCell(id: string) {
    cellRefs.current.get(id)?.measureInWindow((x, y, w, h) => {
      cellRects.current.set(id, { x, y, w, h })
    })
  }

  function remeasureAllCells() {
    for (const id of cellRefs.current.keys()) measureCell(id)
  }

  function cellIdAt(px: number, py: number): string | undefined {
    for (const [id, r] of cellRects.current) {
      if (px >= r.x && px <= r.x + r.w && py >= r.y && py <= r.y + r.h) return id
    }
    return undefined
  }

  // Claimed only for horizontal-dominant drags while in Select mode, so a
  // vertical scroll of the grid still flows to the FlatList underneath. Once
  // granted, it toggles every cell the finger crosses (any direction), each at
  // most once per drag. `toggleSelected` here is stable (functional setState).
  const dragSelect = useRef(
    PanResponder.create({
      onMoveShouldSetPanResponder: (_e, g) =>
        selectingRef.current && Math.abs(g.dx) > Math.abs(g.dy) && Math.abs(g.dx) > 8,
      onPanResponderGrant: (e) => {
        dragVisited.current = new Set()
        const id = cellIdAt(e.nativeEvent.pageX, e.nativeEvent.pageY)
        if (id) {
          dragVisited.current.add(id)
          toggleSelected(id)
        }
      },
      onPanResponderMove: (e) => {
        const id = cellIdAt(e.nativeEvent.pageX, e.nativeEvent.pageY)
        if (id && !dragVisited.current.has(id)) {
          dragVisited.current.add(id)
          toggleSelected(id)
        }
      },
    }),
  ).current

  const sortedPages = [...pages].sort((a, b) => a.position - b.position)
  const selectedPages = sortedPages.filter((p) => selectedIds.has(p.id))
  const moveTargets = hnotes.filter((h: Hnote) => h.id !== hnoteId)

  function invalidate(alsoTarget?: string) {
    qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) })
    if (alsoTarget) qc.invalidateQueries({ queryKey: hnoteKeys.pages(alsoTarget) })
    qc.invalidateQueries({ queryKey: hnoteKeys.all })
  }

  function resetSelection() {
    setSelecting(false)
    setSelectedIds(new Set())
    setMovePickerOpen(false)
  }

  function toggleSelected(pageId: string) {
    setSelectedIds((prev) => {
      const next = new Set(prev)
      if (next.has(pageId)) next.delete(pageId)
      else next.add(pageId)
      return next
    })
  }

  function handleAddPage() {
    const labels = PAGE_TEMPLATES.map((t) => t.label)
    const options = ['Same as Current', ...labels, 'Cancel']
    ActionSheetIOS.showActionSheetWithOptions(
      { options, cancelButtonIndex: options.length - 1, title: 'New Page Template' },
      (buttonIndex) => {
        if (buttonIndex === options.length - 1) return // Cancel
        const template = buttonIndex === 0 ? activePageTemplate : PAGE_TEMPLATES[buttonIndex - 1]?.value
        if (!template) return
        repo.createPage(hnoteId, undefined, template)
        invalidate()
      },
    )
  }

  function handleDuplicate() {
    if (selectedIds.size === 0) return
    repo.duplicatePages(hnoteId, [...selectedIds])
    invalidate()
    resetSelection()
  }

  function handleMoveTo(target: Hnote) {
    repo.movePages([...selectedIds], target.id)
    invalidate(target.id)
    resetSelection()
  }

  async function handleExport() {
    if (selectedPages.length === 0) return
    setExporting(true)
    try {
      await sharePagesAsPdf(selectedPages, `hnote_${hnoteId}_pages.pdf`)
    } catch (err) {
      console.warn('Export pages failed', err)
      Alert.alert('Export failed', 'Could not export the selected pages.')
    } finally {
      setExporting(false)
    }
  }

  function handleDelete() {
    if (selectedIds.size === 0) return
    Alert.alert('Delete Pages', `Delete ${selectedIds.size} page(s)? This cannot be undone.`, [
      { text: 'Cancel', style: 'cancel' },
      {
        text: 'Delete',
        style: 'destructive',
        onPress: () => {
          for (const id of selectedIds) repo.deletePage(id)
          invalidate()
          resetSelection()
        },
      },
    ])
  }

  return (
    <Modal visible={visible} animationType="slide" onRequestClose={onClose}>
      <SafeAreaView style={styles.container} edges={['top', 'bottom']}>
        <View style={styles.header}>
          <Text style={styles.title}>Pages</Text>
          <View style={styles.headerActions}>
            <TouchableOpacity style={styles.headerBtn} onPress={handleAddPage}>
              <Text style={styles.headerBtnText}>+ Add</Text>
            </TouchableOpacity>
            <TouchableOpacity
              style={[styles.headerBtn, selecting && styles.headerBtnActive]}
              onPress={() => (selecting ? resetSelection() : setSelecting(true))}
            >
              <Text style={styles.headerBtnText}>{selecting ? 'Done' : 'Select'}</Text>
            </TouchableOpacity>
            <TouchableOpacity style={styles.headerBtn} onPress={onClose}>
              <Text style={styles.headerBtnText}>Close</Text>
            </TouchableOpacity>
          </View>
        </View>

        <View style={styles.gridContainer} {...dragSelect.panHandlers}>
          <FlatList
            data={sortedPages}
            key={selecting ? 'selecting' : 'browsing'}
            keyExtractor={(p) => p.id}
            numColumns={3}
            contentContainerStyle={styles.grid}
            columnWrapperStyle={styles.gridRow}
            onScroll={remeasureAllCells}
            scrollEventThrottle={100}
            renderItem={({ item, index }) => {
              const selected = selectedIds.has(item.id)
              return (
                <View
                  style={styles.thumbWrap}
                  ref={(node) => {
                    if (node) cellRefs.current.set(item.id, node)
                    else cellRefs.current.delete(item.id)
                  }}
                  onLayout={() => measureCell(item.id)}
                >
                  <TouchableOpacity
                    activeOpacity={0.7}
                    onPress={() => {
                      if (selecting) toggleSelected(item.id)
                      else {
                        onJumpToPage(index)
                        onClose()
                      }
                    }}
                  >
                    <View style={[styles.thumb, selected && styles.thumbSelected]}>
                      {item.previewUrl ? (
                        <Image source={{ uri: item.previewUrl }} style={styles.thumbImage} />
                      ) : item.backgroundUrl ? (
                        <Image source={{ uri: item.backgroundUrl }} style={styles.thumbImage} />
                      ) : (
                        <TemplateThumb template={item.template} style={styles.thumbImage} />
                      )}
                      {selecting && (
                        <View style={[styles.checkmark, selected && styles.checkmarkOn]}>
                          {selected && <Text style={styles.checkmarkText}>✓</Text>}
                        </View>
                      )}
                    </View>
                    <Text style={styles.thumbLabel}>{index + 1}</Text>
                  </TouchableOpacity>
                </View>
              )
            }}
          />
        </View>

        {selecting && (
          <View style={styles.actionsBar}>
            <Text style={styles.actionsCount}>{selectedIds.size} selected</Text>
            <TouchableOpacity
              style={styles.actionBtn}
              disabled={selectedIds.size === 0}
              onPress={handleDuplicate}
            >
              <Text style={styles.actionBtnText}>Duplicate</Text>
            </TouchableOpacity>
            <TouchableOpacity
              style={styles.actionBtn}
              disabled={selectedIds.size === 0 || moveTargets.length === 0}
              onPress={() => setMovePickerOpen(true)}
            >
              <Text style={styles.actionBtnText}>Move to…</Text>
            </TouchableOpacity>
            <TouchableOpacity
              style={styles.actionBtn}
              disabled={selectedIds.size === 0 || exporting}
              onPress={handleExport}
            >
              <Text style={styles.actionBtnText}>{exporting ? 'Exporting…' : 'Export'}</Text>
            </TouchableOpacity>
            <TouchableOpacity
              style={styles.actionBtn}
              disabled={selectedIds.size === 0}
              onPress={handleDelete}
            >
              <Text style={[styles.actionBtnText, styles.actionBtnDanger]}>Delete</Text>
            </TouchableOpacity>
          </View>
        )}

        {movePickerOpen && (
          <View style={styles.movePicker}>
            <Text style={styles.movePickerTitle}>Move {selectedIds.size} page(s) to:</Text>
            <FlatList
              data={moveTargets}
              keyExtractor={(h) => h.id}
              renderItem={({ item }) => (
                <TouchableOpacity style={styles.moveTarget} onPress={() => handleMoveTo(item)}>
                  <Text style={styles.moveTargetText}>{item.title ?? 'Untitled'}</Text>
                </TouchableOpacity>
              )}
            />
            <TouchableOpacity style={styles.headerBtn} onPress={() => setMovePickerOpen(false)}>
              <Text style={styles.headerBtnText}>Cancel</Text>
            </TouchableOpacity>
          </View>
        )}
      </SafeAreaView>
    </Modal>
  )
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0a0a0a' },
  header: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    paddingHorizontal: 16,
    paddingVertical: 10,
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
  },
  title: { fontSize: 17, fontWeight: '600', color: '#e5e5e5' },
  headerActions: { flexDirection: 'row', gap: 8 },
  headerBtn: {
    paddingHorizontal: 12,
    paddingVertical: 6,
    borderRadius: 8,
    backgroundColor: '#262626',
  },
  headerBtnActive: { backgroundColor: '#1d4ed8' },
  headerBtnText: { fontSize: 13, color: '#d4d4d4', fontWeight: '500' },
  gridContainer: { flex: 1 },
  grid: { padding: 12 },
  gridRow: { gap: 12 },
  thumbWrap: { flex: 1 / 3, marginBottom: 12, alignItems: 'center' },
  thumb: {
    width: '100%',
    aspectRatio: PAGE_ASPECT_RATIO,
    borderRadius: 6,
    overflow: 'hidden',
    backgroundColor: '#ffffff',
    borderWidth: 2,
    borderColor: '#262626',
  },
  thumbSelected: { borderColor: '#1d4ed8' },
  thumbImage: { width: '100%', height: '100%', resizeMode: 'cover' },
  thumbLabel: { fontSize: 11, color: '#737373', marginTop: 4 },
  checkmark: {
    position: 'absolute',
    top: 6,
    right: 6,
    width: 22,
    height: 22,
    borderRadius: 11,
    borderWidth: 1.5,
    borderColor: '#1d4ed8',
    backgroundColor: 'rgba(255,255,255,0.85)',
    alignItems: 'center',
    justifyContent: 'center',
  },
  checkmarkOn: { backgroundColor: '#1d4ed8' },
  checkmarkText: { fontSize: 13, color: '#ffffff', fontWeight: '700' },
  actionsBar: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 10,
    paddingHorizontal: 16,
    paddingVertical: 10,
    borderTopWidth: 1,
    borderTopColor: '#262626',
  },
  actionsCount: { fontSize: 12, color: '#737373', flex: 1 },
  actionBtn: {
    paddingHorizontal: 12,
    paddingVertical: 8,
    borderRadius: 8,
    backgroundColor: '#262626',
  },
  actionBtnText: { fontSize: 13, color: '#d4d4d4', fontWeight: '500' },
  actionBtnDanger: { color: '#f87171' },
  movePicker: {
    position: 'absolute',
    left: 24,
    right: 24,
    top: '20%',
    maxHeight: '55%',
    backgroundColor: '#171717',
    borderRadius: 12,
    borderWidth: 1,
    borderColor: '#404040',
    padding: 16,
    gap: 10,
  },
  movePickerTitle: { fontSize: 14, color: '#e5e5e5', fontWeight: '600' },
  moveTarget: {
    paddingVertical: 10,
    paddingHorizontal: 8,
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
  },
  moveTargetText: { fontSize: 14, color: '#d4d4d4' },
})
