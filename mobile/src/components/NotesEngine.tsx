import { useCallback, useEffect, useRef, useState } from 'react'
import { ActivityIndicator, AppState, Linking, StyleSheet, Text, TouchableOpacity, View } from 'react-native'
import { WebView, type WebViewMessageEvent } from 'react-native-webview'
import Storage from 'expo-sqlite/kv-store'
import { useCreateNote, useEngineBaseUrl, useFiles, useNoteDraft, useNotes, useUpdateNote } from '@notes-engine'
import { NOTES_HTML } from '@/generated/notesHtml'
import type { EditorInbound, EditorOutbound, NoteMode, NotePosition } from '../../../shared/notesEngine/src/editorBridge'
import { handleAttachmentMessage } from '@/lib/attachmentBridge'

export type MobileEditorHandle = { insert: (text: string) => void; command: (name: string) => void; jump: (offset: number) => void; blur: () => void; flush: () => Promise<void>; exportPdf: () => void }
export type NotesEngineProps = {
  noteId: string; title: string; initialContent: string; mode: NoteMode; theme: 'dark' | 'light'
  onModeChange: (mode: NoteMode) => void; onNavigate: (id: string, offset?: number) => void
  onQuickSwitch?: () => void; onEntityNavigate?: (type: string, id: string) => void
  onReady?: (handle: MobileEditorHandle) => void
  onEditingChange?: (editing: boolean) => void
}
export function NotesEngine(props: NotesEngineProps) { return <MobileNoteEditor key={props.noteId} {...props} /> }
function MobileNoteEditor(props: NotesEngineProps) {
  const draft = useNoteDraft(props.noteId, props.initialContent)
  const { data: notes = [] } = useNotes()
  const { data: files = [] } = useFiles()
  const baseUrl = useEngineBaseUrl()
  const create = useCreateNote()
  const update = useUpdateNote()
  const web = useRef<WebView>(null)
  const ready = useRef(false)
  const version = useRef(0)
  const mounted = useRef(true)
  const position = useRef<NotePosition | undefined>(undefined)
  const positionLoad = useRef<Promise<void>>(Promise.resolve())
  const [attempt, setAttempt] = useState(0)
  const [status, setStatus] = useState<'loading' | 'ready' | 'error'>('loading')
  const [error, setError] = useState('')
  const latest = useRef({ props, draft, notes, create, files, baseUrl })
  latest.current = { props, draft, notes, create, files, baseUrl }
  const send = useCallback((message: EditorInbound) => {
    web.current?.injectJavaScript(`window.dispatchEvent(new MessageEvent('message',{data:${JSON.stringify(JSON.stringify(message))}}));true;`)
  }, [])
  const push = useCallback(() => {
    if (!ready.current) return
    const { props, draft, notes, files, baseUrl } = latest.current
    send({ type: 'state', noteId: props.noteId, title: props.title, content: draft.value.current, notes, version: version.current, mode: props.mode, theme: props.theme, baseUrl, position: position.current, files })
  }, [send])
  useEffect(push, [draft.content, notes, props.title, props.mode, props.theme, files, push])
  useEffect(() => {
    let canceled = false
    positionLoad.current = Storage.getItem('twozero.notes.position.' + props.noteId).then(raw => {
      try { if (raw) position.current = JSON.parse(raw) } catch { /* old cache */ }
      if (!canceled) push()
    }).catch(() => {})
    return () => { canceled = true }
  }, [props.noteId, push])
  useEffect(() => {
    const sub = AppState.addEventListener('change', state => { if (state !== 'active') { send({ type: 'blur' }); latest.current.props.onEditingChange?.(false); void draft.flush() } })
    return () => sub.remove()
  }, [draft.flush])
  useEffect(() => {
    mounted.current = true
    const timer = setTimeout(() => { if (!ready.current) { setStatus('error'); setError('The editor did not finish loading.') } }, 10000)
    return () => { mounted.current = false; clearTimeout(timer) }
  }, [attempt])
  const handleMessage = useCallback(async (event: WebViewMessageEvent) => {
    let message: EditorOutbound
    try { message = JSON.parse(event.nativeEvent.data) } catch { return }
    if (await handleAttachmentMessage(message, reply => { if (mounted.current) send(reply) })) return
    const { props, draft, create } = latest.current
    if (message.type === 'ready') {
      await positionLoad.current
      if (!mounted.current) return
      ready.current = true; setStatus('ready'); push()
      props.onReady?.({ insert: text => send({ type: 'insert', text }), command: name => send({ type: 'command', name }), jump: offset => send({ type: 'jump', offset }), blur: () => send({ type: 'blur' }), flush: draft.flush, exportPdf: () => send({ type: 'export-note' }) })
    } else if (message.type === 'rename') {
      const title = (props.title.includes('/') ? props.title.slice(0, props.title.lastIndexOf('/') + 1) : '') + message.title
      if (title !== props.title) try { await draft.flush(); await update.mutateAsync({ id: props.noteId, body: { title } }) } catch { setError('Could not rename the note. Please retry.') }
    } else if (message.type === 'editing' && message.noteId === props.noteId) props.onEditingChange?.(message.editing)
    else if (message.type === 'quickSwitch') props.onQuickSwitch?.()
    else if (message.type === 'entity') { await draft.flush(); props.onEntityNavigate?.(message.entityType, message.id) }
    else if (message.type === 'change' && message.noteId === props.noteId && message.version > version.current) {
      version.current = message.version; draft.change(message.content)
    } else if (message.type === 'navigate') {
      await draft.flush(); props.onNavigate(message.noteId, message.offset)
    } else if (message.type === 'create') {
      try { const note = await create.mutateAsync({ title: message.title }); if (mounted.current) send({ type: 'created', requestId: message.requestId, note }) }
      catch { send({ type: 'created', requestId: message.requestId, error: 'Could not create note. Please retry.' }) }
    } else if (message.type === 'position' && message.noteId === props.noteId) {
      position.current = message.position; void Storage.setItem('twozero.notes.position.' + props.noteId, JSON.stringify(message.position))
    } else if (message.type === 'mode') props.onModeChange(message.mode)
    else if (message.type === 'external' && /^(https?:\/\/|mailto:)/i.test(message.url)) void Linking.openURL(message.url)
    else if (message.type === 'error') { ready.current = false; setStatus('error'); setError('The editor could not load. Your saved note is still available.') }
  }, [push, send])
  return <View style={styles.container}>
    {error && status === 'ready' && <Text accessibilityRole="alert" style={styles.error}>{error}</Text>}
    {draft.error && <TouchableOpacity onPress={() => void draft.flush()}><Text style={styles.error}>{draft.error}</Text></TouchableOpacity>}
    <WebView key={attempt} ref={web} source={{ html: NOTES_HTML }} originWhitelist={['*']}
      onMessage={handleMessage} javaScriptEnabled domStorageEnabled keyboardDisplayRequiresUserAction={false}
      hideKeyboardAccessoryView allowsInlineMediaPlayback automaticallyAdjustContentInsets={false}
      onLoadStart={() => { ready.current = false; setStatus('loading') }}
      onError={() => { setStatus('error'); setError('The editor could not load.') }}
      onContentProcessDidTerminate={() => { ready.current = false; setStatus('error'); setError('The editor was interrupted. Reload to continue.') }}
      onShouldStartLoadWithRequest={request => {
        if (request.url === 'about:blank' || request.url.startsWith('data:')) return true
        if (/^https?:\/\//i.test(request.url)) void Linking.openURL(request.url)
        return false
      }}
      style={styles.container} />
    {status !== 'ready' && <View style={styles.overlay}>
      {status === 'loading' ? <><ActivityIndicator color="#a78bfa" /><Text style={styles.label}>Opening note…</Text></> : <>
        <Text style={styles.label}>{error}</Text>
        <TouchableOpacity style={styles.button} onPress={() => { ready.current = false; setStatus('loading'); setAttempt(value => value + 1) }}><Text style={styles.label}>Reload editor</Text></TouchableOpacity>
      </>}
    </View>}
  </View>
}
const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#1e1e1e' }, overlay: { position: 'absolute', top: 0, bottom: 0, left: 0, right: 0, backgroundColor: '#1e1e1e', alignItems: 'center', justifyContent: 'center', padding: 24, gap: 16 },
  label: { color: '#d4d4d4', textAlign: 'center' }, button: { padding: 14, borderRadius: 8, backgroundColor: '#393942' }, error: { padding: 12, color: '#fca5a5' },
})
