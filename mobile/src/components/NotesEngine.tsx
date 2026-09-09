import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import {
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  TouchableOpacity,
  View,
} from 'react-native'
import Markdown, { renderRules as defaultMarkdownRules } from 'react-native-markdown-display'
import type { ASTNode, RenderRules } from 'react-native-markdown-display'
import * as ImagePicker from 'expo-image-picker'
import * as DocumentPicker from 'expo-document-picker'
import {
  AUTOSAVE_MS,
  parseEmbedAlt,
  resizeEmbedInMarkdown,
  resolveFileUrl,
  useUpdateNote,
  useUploadFile,
  useEngineBaseUrl,
} from '@notes-engine'
import { ResizableImageEmbed, ResizablePdfEmbed } from '@/components/NoteEmbedViews'
import {
  insertChecklist,
  parseTaskLink,
  renderInteractiveChecklists,
  toggleTaskAtOffset,
  type EditorSelection,
} from '@/components/notesEngineUtils'

export type NotesEngineProps = {
  noteId: string
  initialContent: string
}

function nodeHasImage(node: ASTNode): boolean {
  return (
    node.children?.some((c) => c.type === 'image' || nodeHasImage(c)) ?? false
  )
}

function nodeHasTaskLink(node: ASTNode): boolean {
  return (
    (node.type === 'link' && parseTaskLink(String(node.attributes.href ?? '')) !== null) ||
    node.children?.some(nodeHasTaskLink) === true
  )
}

export function NotesEngine({ noteId, initialContent }: NotesEngineProps) {
  const { mutate: updateNote } = useUpdateNote()
  const { mutateAsync: uploadFile } = useUploadFile()
  const base = useEngineBaseUrl()

  const [content, setContent] = useState(initialContent)
  const [selection, setSelection] = useState<EditorSelection>({
    start: initialContent.length,
    end: initialContent.length,
  })
  const autosaveTimer = useRef<ReturnType<typeof setTimeout> | null>(null)
  const contentRef = useRef(content)
  const lastSavedContentRef = useRef(initialContent)
  const selectionRef = useRef(selection)
  const editorRef = useRef<TextInput>(null)

  useEffect(() => {
    contentRef.current = content
  }, [content])

  useEffect(
    () => () => {
      if (autosaveTimer.current) clearTimeout(autosaveTimer.current)
      if (contentRef.current !== lastSavedContentRef.current) {
        updateNote({ id: noteId, body: { content: contentRef.current } })
      }
    },
    [noteId, updateNote],
  )

  const scheduleAutosave = useCallback(
    (value: string) => {
      if (autosaveTimer.current) clearTimeout(autosaveTimer.current)
      autosaveTimer.current = setTimeout(() => {
        autosaveTimer.current = null
        lastSavedContentRef.current = value
        updateNote({ id: noteId, body: { content: value } })
      }, AUTOSAVE_MS)
    },
    [noteId, updateNote],
  )

  const handleChangeText = useCallback(
    (value: string) => {
      contentRef.current = value
      setContent(value)
      scheduleAutosave(value)
    },
    [scheduleAutosave],
  )

  const handleChecklist = useCallback(() => {
    const edit = insertChecklist(contentRef.current, selectionRef.current)
    contentRef.current = edit.content
    selectionRef.current = edit.selection
    setContent(edit.content)
    setSelection(edit.selection)
    scheduleAutosave(edit.content)
    editorRef.current?.focus()
  }, [scheduleAutosave])

  // WAB-192: a drag-resize is written into the note as `![alt|WxH](src)`
  // (Obsidian's convention, shared with desktop) so it survives reopening.
  const handleEmbedResize = useCallback(
    (embed: { alt: string; src: string }, size: { width: number; height: number }) => {
      const value = resizeEmbedInMarkdown(contentRef.current, embed, size)
      if (value === contentRef.current) return
      contentRef.current = value
      setContent(value)
      scheduleAutosave(value)
    },
    [scheduleAutosave],
  )

  const handleToggleTask = useCallback(
    (offset: number) => {
      const value = toggleTaskAtOffset(contentRef.current, offset)
      if (value === contentRef.current) return
      contentRef.current = value
      setContent(value)
      scheduleAutosave(value)
    },
    [scheduleAutosave],
  )

  async function handlePickImage() {
    const result = await ImagePicker.launchImageLibraryAsync({
      mediaTypes: ['images'],
      quality: 0.8,
      base64: false,
    })
    if (result.canceled || !result.assets[0]) return

    const asset = result.assets[0]
    const ext = asset.uri.split('.').pop() ?? 'jpg'
    const mimeType = `image/${ext === 'jpg' ? 'jpeg' : ext}`

    const formFile = {
      uri: asset.uri,
      name: asset.fileName ?? `photo.${ext}`,
      type: mimeType,
    } as unknown as File

    const uploaded = await uploadFile(formFile)
    const markdown = `![${uploaded.name}](${uploaded.url})\n`
    const newContent = contentRef.current + markdown
    contentRef.current = newContent
    setContent(newContent)
    const nextSelection = { start: newContent.length, end: newContent.length }
    selectionRef.current = nextSelection
    setSelection(nextSelection)
    scheduleAutosave(newContent)
  }

  async function handlePickDocument() {
    const result = await DocumentPicker.getDocumentAsync({
      type: ['application/pdf', 'image/*'],
      copyToCacheDirectory: true,
    })
    if (result.canceled || !result.assets[0]) return

    const asset = result.assets[0]
    const formFile = {
      uri: asset.uri,
      name: asset.name,
      type: asset.mimeType ?? 'application/octet-stream',
    } as unknown as File

    const uploaded = await uploadFile(formFile)
    const markdown =
      uploaded.mimeType === 'application/pdf' && uploaded.thumbnailUrl
        ? `![📄 ${uploaded.name}](${uploaded.thumbnailUrl} "open:${uploaded.url}")\n`
        : `![${uploaded.name}](${uploaded.url})\n`

    const newContent = contentRef.current + markdown
    contentRef.current = newContent
    setContent(newContent)
    const nextSelection = { start: newContent.length, end: newContent.length }
    selectionRef.current = nextSelection
    setSelection(nextSelection)
    scheduleAutosave(newContent)
  }

  // Inline markdown images live inside a Text-based textgroup by default, which
  // cannot host View wrappers and breaks Image loading. When a textgroup
  // contains images, render as a block-level column instead.
  const markdownRules: RenderRules = useMemo(
    () => ({
      textgroup: (node, children, _parent, styles) => {
        if (nodeHasImage(node)) {
          return (
            <View key={node.key} style={embedStyles.blockGroup}>
              {children}
            </View>
          )
        }
        return (
          <Text key={node.key} style={styles.textgroup}>
            {children}
          </Text>
        )
      },
      list_item: (node, children, parent, styles, inheritedStyles) => {
        if (!nodeHasTaskLink(node)) {
          return defaultMarkdownRules.list_item?.(
            node,
            children,
            parent,
            styles,
            inheritedStyles,
          )
        }
        return (
          <View key={node.key} style={styles._VIEW_SAFE_list_item}>
            <View style={styles._VIEW_SAFE_bullet_list_content}>{children}</View>
          </View>
        )
      },
      image: (node) => {
        const rawSrc = String(node.attributes.src ?? '')
        const rawAlt = String(node.attributes.alt ?? '')
        const src = resolveFileUrl(rawSrc, base)
        const { label, width, height } = parseEmbedAlt(rawAlt)
        const title = String(node.attributes.title ?? '')
        const isPdf = title.startsWith('open:')
        const pdfUrl = isPdf ? resolveFileUrl(title.slice('open:'.length), base) : null
        const initialSize = { width, height }
        const onResizeEnd = (size: { width: number; height: number }) =>
          handleEmbedResize({ alt: rawAlt, src: rawSrc }, size)

        if (isPdf && pdfUrl) {
          return (
            <ResizablePdfEmbed
              key={node.key}
              pdfUrl={pdfUrl}
              thumbnailUrl={src}
              label={label}
              initialSize={initialSize}
              onResizeEnd={onResizeEnd}
            />
          )
        }

        return (
          <ResizableImageEmbed
            key={node.key}
            src={src}
            alt={label}
            initialSize={initialSize}
            onResizeEnd={onResizeEnd}
          />
        )
      },
      link: (node, children, parent, styles, onLinkPress) => {
        const task = parseTaskLink(String(node.attributes.href ?? ''))
        if (!task) {
          return defaultMarkdownRules.link?.(node, children, parent, styles, onLinkPress)
        }
        return (
          <Text
            key={node.key}
            style={styles.taskCheckbox}
            onPress={() => handleToggleTask(task.offset)}
            accessibilityRole="checkbox"
            accessibilityState={{ checked: task.checked }}
            accessibilityLabel={
              task.checked ? 'Mark checklist item incomplete' : 'Mark checklist item complete'
            }
          >
            {children}
          </Text>
        )
      },
    }),
    [base, handleEmbedResize, handleToggleTask],
  )

  return (
    <View style={styles.container}>
      <View style={styles.toolbar}>
        <TouchableOpacity
          onPress={handleChecklist}
          style={[styles.toolbarBtn, styles.checklistBtn]}
          accessibilityRole="button"
          accessibilityLabel="Checklist"
        >
          <Text style={[styles.toolbarBtnText, styles.checklistBtnText]}>☐ Checklist</Text>
        </TouchableOpacity>
        <TouchableOpacity onPress={handlePickImage} style={styles.toolbarBtn}>
          <Text style={styles.toolbarBtnText}>Photo</Text>
        </TouchableOpacity>
        <TouchableOpacity onPress={handlePickDocument} style={styles.toolbarBtn}>
          <Text style={styles.toolbarBtnText}>File</Text>
        </TouchableOpacity>
      </View>

      <View style={styles.editorPane}>
        <TextInput
          ref={editorRef}
          style={styles.editor}
          value={content}
          onChangeText={handleChangeText}
          selection={selection}
          onSelectionChange={({ nativeEvent }) => {
            selectionRef.current = nativeEvent.selection
            setSelection(nativeEvent.selection)
          }}
          multiline
          placeholder="Write in markdown..."
          placeholderTextColor="#404040"
          textAlignVertical="top"
          autoCorrect={false}
          spellCheck={false}
          autoFocus
        />
      </View>

      <View style={styles.previewHeader}>
        <Text style={styles.previewLabel}>Preview</Text>
        <Text style={styles.liveLabel}>Live</Text>
      </View>
      <ScrollView
        style={styles.viewer}
        contentContainerStyle={styles.viewerContent}
        keyboardShouldPersistTaps="handled"
      >
        {content.trim() ? (
          <Markdown style={markdownStyles} rules={markdownRules}>
            {renderInteractiveChecklists(content)}
          </Markdown>
        ) : (
          <Text style={styles.emptyStateText}>Markdown appears here as you type.</Text>
        )}
      </ScrollView>
    </View>
  )
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0a0a0a' },
  toolbar: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 12,
    paddingVertical: 8,
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
    gap: 8,
    justifyContent: 'flex-end',
  },
  toolbarBtn: {
    paddingHorizontal: 10,
    paddingVertical: 4,
    borderRadius: 8,
    backgroundColor: '#262626',
  },
  toolbarBtnText: { fontSize: 12, color: '#d4d4d4', fontWeight: '500' },
  checklistBtn: { backgroundColor: '#1a3a1a', marginRight: 'auto' },
  checklistBtnText: { color: '#4ade80' },
  editorPane: {
    flex: 1,
    minHeight: 120,
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
  },
  editor: {
    flex: 1,
    padding: 16,
    fontSize: 15,
    lineHeight: 24,
    color: '#e5e5e5',
    fontFamily: 'monospace',
  },
  previewHeader: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 16,
    paddingTop: 8,
  },
  previewLabel: { color: '#737373', fontSize: 11, fontWeight: '600', textTransform: 'uppercase' },
  liveLabel: { color: '#4ade80', fontSize: 10, marginLeft: 6 },
  viewer: { flex: 1, minHeight: 120 },
  viewerContent: { padding: 16 },
  emptyStateText: { fontSize: 13, color: '#525252' },
})

const embedStyles = StyleSheet.create({
  blockGroup: {
    width: '100%',
    flexDirection: 'column',
    alignItems: 'stretch',
  },
})

const markdownStyles = StyleSheet.create({
  body: { color: '#e5e5e5', fontSize: 15, lineHeight: 22 },
  heading1: { color: '#e5e5e5', fontSize: 24, fontWeight: '700', marginTop: 16, marginBottom: 8 },
  heading2: { color: '#e5e5e5', fontSize: 20, fontWeight: '700', marginTop: 14, marginBottom: 6 },
  heading3: { color: '#e5e5e5', fontSize: 17, fontWeight: '600', marginTop: 12, marginBottom: 6 },
  heading4: { color: '#d4d4d4', fontSize: 15, fontWeight: '600', marginTop: 10, marginBottom: 4 },
  heading5: { color: '#d4d4d4', fontSize: 14, fontWeight: '600', marginTop: 8, marginBottom: 4 },
  heading6: { color: '#737373', fontSize: 13, fontWeight: '600', marginTop: 8, marginBottom: 4 },
  paragraph: { marginTop: 0, marginBottom: 12 },
  link: { color: '#3b82f6' },
  taskCheckbox: { color: '#4ade80', fontSize: 18, lineHeight: 22 },
  blockquote: {
    backgroundColor: '#171717',
    borderLeftWidth: 3,
    borderLeftColor: '#404040',
    paddingHorizontal: 12,
    paddingVertical: 4,
    marginVertical: 8,
  },
  code_inline: {
    backgroundColor: '#171717',
    color: '#e5e5e5',
    fontFamily: 'monospace',
    fontSize: 14,
    paddingHorizontal: 4,
    borderRadius: 4,
  },
  code_block: {
    backgroundColor: '#171717',
    color: '#e5e5e5',
    fontFamily: 'monospace',
    fontSize: 14,
    padding: 12,
    borderRadius: 8,
    borderWidth: 1,
    borderColor: '#262626',
  },
  fence: {
    backgroundColor: '#171717',
    color: '#e5e5e5',
    fontFamily: 'monospace',
    fontSize: 14,
    padding: 12,
    borderRadius: 8,
    borderWidth: 1,
    borderColor: '#262626',
  },
  list_item: { marginBottom: 4 },
  bullet_list: { marginBottom: 12 },
  ordered_list: { marginBottom: 12 },
  hr: { backgroundColor: '#262626', height: 1, marginVertical: 16 },
  table: { borderWidth: 1, borderColor: '#262626', borderRadius: 6, marginVertical: 8 },
  th: {
    backgroundColor: '#171717',
    padding: 6,
    borderColor: '#262626',
    color: '#e5e5e5',
    fontWeight: '600',
  },
  td: { padding: 6, borderColor: '#262626', color: '#e5e5e5' },
  tr: { borderBottomWidth: 1, borderColor: '#262626' },
})
