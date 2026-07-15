import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import {
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  TouchableOpacity,
  View,
} from 'react-native'
import Markdown from 'react-native-markdown-display'
import type { RenderRules } from 'react-native-markdown-display'
import * as ImagePicker from 'expo-image-picker'
import * as DocumentPicker from 'expo-document-picker'
import { AUTOSAVE_MS, resolveFileUrl, useUpdateNote, useUploadFile, useEngineBaseUrl } from '@notes-engine'
import { ResizableImageEmbed, ResizablePdfEmbed } from '@/components/NoteEmbedViews'

export type NotesEngineProps = {
  noteId: string
  initialContent: string
}

type AstNode = { type: string; key: string; children?: AstNode[] }

// react-native-markdown-display's markdown-it has no GFM task-list plugin, so
// `- [ ]` renders as literal text. For the (read-only) viewer we swap the task
// marker for a checkbox glyph so notes written with checkboxes on desktop still
// render as boxes here. Editing still shows the raw markdown in the TextInput.
function renderTaskCheckboxes(md: string): string {
  return md.replace(/^(\s*(?:[-*+]|\d+[.)])\s+)\[([ xX])\]\s+/gm, (_m, prefix, mark) =>
    `${prefix}${mark === ' ' ? '☐' : '☑'} `,
  )
}

function nodeHasImage(node: AstNode): boolean {
  return (
    node.children?.some((c) => c.type === 'image' || nodeHasImage(c)) ?? false
  )
}

export function NotesEngine({ noteId, initialContent }: NotesEngineProps) {
  const { mutate: updateNote } = useUpdateNote()
  const { mutateAsync: uploadFile } = useUploadFile()
  const base = useEngineBaseUrl()

  const [content, setContent] = useState(initialContent)
  const [mode, setMode] = useState<'view' | 'edit'>('view')
  const autosaveTimer = useRef<ReturnType<typeof setTimeout> | null>(null)
  const contentRef = useRef(content)

  useEffect(() => {
    contentRef.current = content
  }, [content])

  const scheduleAutosave = useCallback(
    (value: string) => {
      if (autosaveTimer.current) clearTimeout(autosaveTimer.current)
      autosaveTimer.current = setTimeout(() => {
        updateNote({ id: noteId, body: { content: value } })
      }, AUTOSAVE_MS)
    },
    [noteId, updateNote],
  )

  const handleChangeText = useCallback(
    (value: string) => {
      setContent(value)
      scheduleAutosave(value)
    },
    [scheduleAutosave],
  )

  function handleDone() {
    if (autosaveTimer.current) {
      clearTimeout(autosaveTimer.current)
      autosaveTimer.current = null
    }
    updateNote({ id: noteId, body: { content: contentRef.current } })
    setMode('view')
  }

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
    setContent(newContent)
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
    setContent(newContent)
    scheduleAutosave(newContent)
  }

  // Inline markdown images live inside a Text-based textgroup by default, which
  // cannot host View wrappers and breaks Image loading. When a textgroup
  // contains images, render as a block-level column instead.
  const markdownRules: RenderRules = useMemo(
    () => ({
      textgroup: (node, children, _parent, styles) => {
        if (nodeHasImage(node as AstNode)) {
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
      image: (node) => {
        const src = resolveFileUrl(String(node.attributes.src ?? ''), base)
        const alt = String(node.attributes.alt ?? '')
        const title = String(node.attributes.title ?? '')
        const isPdf = title.startsWith('open:')
        const pdfUrl = isPdf ? resolveFileUrl(title.slice('open:'.length), base) : null

        if (isPdf && pdfUrl) {
          return (
            <ResizablePdfEmbed
              key={node.key}
              pdfUrl={pdfUrl}
              thumbnailUrl={src}
              label={alt}
            />
          )
        }

        return <ResizableImageEmbed key={node.key} src={src} alt={alt} />
      },
    }),
    [base],
  )

  return (
    <View style={styles.container}>
      <View style={styles.toolbar}>
        <TouchableOpacity onPress={handlePickImage} style={styles.toolbarBtn}>
          <Text style={styles.toolbarBtnText}>Photo</Text>
        </TouchableOpacity>
        <TouchableOpacity onPress={handlePickDocument} style={styles.toolbarBtn}>
          <Text style={styles.toolbarBtnText}>File</Text>
        </TouchableOpacity>
        <TouchableOpacity
          onPress={mode === 'edit' ? handleDone : () => setMode('edit')}
          style={[styles.toolbarBtn, styles.toolbarBtnPrimary]}
        >
          <Text style={[styles.toolbarBtnText, styles.toolbarBtnTextPrimary]}>
            {mode === 'edit' ? 'Done' : 'Edit'}
          </Text>
        </TouchableOpacity>
      </View>

      {mode === 'edit' ? (
        <TextInput
          style={styles.editor}
          value={content}
          onChangeText={handleChangeText}
          multiline
          placeholder="Write in markdown..."
          placeholderTextColor="#404040"
          textAlignVertical="top"
          autoCorrect={false}
          spellCheck={false}
          autoFocus
        />
      ) : content.trim() ? (
        <ScrollView style={styles.viewer} contentContainerStyle={styles.viewerContent}>
          <Markdown style={markdownStyles} rules={markdownRules}>{renderTaskCheckboxes(content)}</Markdown>
        </ScrollView>
      ) : (
        <TouchableOpacity style={styles.emptyState} onPress={() => setMode('edit')}>
          <Text style={styles.emptyStateText}>Empty note — tap Edit to write</Text>
        </TouchableOpacity>
      )}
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
  toolbarBtnPrimary: { backgroundColor: '#1a3a1a' },
  toolbarBtnText: { fontSize: 12, color: '#d4d4d4', fontWeight: '500' },
  toolbarBtnTextPrimary: { color: '#4ade80' },
  editor: {
    flex: 1,
    padding: 16,
    fontSize: 15,
    lineHeight: 24,
    color: '#e5e5e5',
    fontFamily: 'monospace',
  },
  viewer: { flex: 1 },
  viewerContent: { padding: 16 },
  emptyState: { flex: 1, alignItems: 'center', justifyContent: 'center', padding: 24 },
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
