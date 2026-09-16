import { useEffect, useMemo, useRef, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { EditorSurface, type EditorSurfaceHandle } from './EditorSurface'
import type { EditorInbound, EditorOutbound, EditorStateMessage } from '@notes-engine/editorBridge'
import type { NoteDocument } from '@notes-engine/knowledge'
import { attachmentPreviewExtension, openAttachment } from '../attachments/preview'
import { configureMobileAttachments, receiveAttachment, attachmentRequest, nextBridgeRequestId } from '../attachments/mobileBridge'
import type { AttachmentTarget } from '@notes-engine/attachments'
import { prepareNoteHtml } from '../../lib/exportNotePdf'
import { appLinkExtension } from '@notes-engine/appLinks'
import { resolveLinearIssue } from '../../lib/linearIssues'

declare global { interface Window { ReactNativeWebView?: { postMessage: (message: string) => void } } }
const send = (message: EditorOutbound) => window.ReactNativeWebView?.postMessage(JSON.stringify(message))
const requests = new Map<string, { resolve: (note: NoteDocument) => void; reject: (error: Error) => void }>()
configureMobileAttachments()
function FileView({ target }: { target: AttachmentTarget }) {
  useEffect(() => openAttachment(target, () => send({ type: 'close-attachment' })), [target])
  return <div className="mobile-editor-loading">Opening attachment…</div>
}
function App() {
  const [attachment, setAttachment] = useState<AttachmentTarget | null>(null)
  const [error, setError] = useState('')
  const [state, setState] = useState<EditorStateMessage | null>(null)
  const current = useRef(state); current.current = state
  const version = useRef(0)
  const queued = useRef<EditorInbound[]>([])
  const handle = useRef<EditorSurfaceHandle | null>(null)
  useEffect(() => {
    const listener = (event: MessageEvent) => {
      let message: EditorInbound
      try { message = JSON.parse(event.data) } catch { return }
      if (message.type === 'attachment-result') { receiveAttachment(message); return }
      if (message.type === 'view-attachment') { setAttachment(message.target); return }
      if (message.type === 'export-note') {
        const note = current.current
        if (note) { setError('Preparing PDF…'); void prepareNoteHtml({ id: note.noteId, title: note.title ?? 'Note', content: handle.current?.view.state.doc.toString() ?? note.content }, note.notes).then(html => attachmentRequest({ type: 'note-export', html })).then(() => setError('')).catch(e => setError(e.message ?? 'Could not export PDF.')) }
        return
      }
      if (message.type === 'state') {
        if (JSON.stringify(message.files) !== JSON.stringify(current.current?.files)) window.dispatchEvent(new Event('twozero:attachments-changed'))
        setState(previous => {
          const content = message.noteId === previous?.noteId && message.version < version.current ? previous.content : message.content
          if (message.noteId !== previous?.noteId) version.current = message.version
          else version.current = Math.max(version.current, message.version)
          return { ...message, content, files: JSON.stringify(previous?.files) === JSON.stringify(message.files) ? previous?.files : message.files }
        })
      } else if (message.type === 'blur') {
        if (document.activeElement instanceof HTMLElement) document.activeElement.blur()
      } else if (message.type === 'insert' || message.type === 'command' || message.type === 'jump') {
        if (!handle.current) queued.current.push(message)
        else if (message.type === 'insert') handle.current.insert(message.text)
        else if (message.type === 'command') handle.current.command(message.name)
        else handle.current.jump(message.offset)
      }
      else if (message.type === 'created') {
        const request = requests.get(message.requestId)
        requests.delete(message.requestId)
        if (message.note) request?.resolve(message.note)
        else request?.reject(new Error(message.error ?? 'Could not create note'))
      }
    }
    window.addEventListener('message', listener)
    send({ type: 'ready' })
    return () => window.removeEventListener('message', listener)
  }, [])
  const baseUrl = state?.baseUrl
  const extensions = useMemo(() => [
    ...(state?.mode === 'source' ? [] : [attachmentPreviewExtension(baseUrl ?? '', state?.files)]),
    // WAB-231: pasted app URLs become `[label](url)` here too; Linear links pick up their title (WAB-217).
    appLinkExtension({ resolve: baseUrl ? ref => resolveLinearIssue(baseUrl, ref) : undefined }),
  ], [state?.mode, baseUrl, state?.files])
  if (attachment) return <FileView target={attachment} />
  if (!state) return <div className="mobile-editor-loading">Opening note…</div>
  return <>{error && <p role="status" style={{ color: '#dadada', padding: 12 }}>{error}</p>}<EditorSurface key={state.noteId} noteId={state.noteId} content={state.content} notes={state.notes} files={state.files} mode={state.mode} theme={state.theme}
    title={state.title} onRename={title => send({ type: 'rename', title })}
    toolbar={false} onEditingChange={editing => send({ type: 'editing', noteId: state.noteId, editing })}
    position={state.position} onReady={value => { handle.current = value; for (const message of queued.current.splice(0)) { if (message.type === 'jump') value.jump(message.offset); else if (message.type === 'insert') value.insert(message.text); else if (message.type === 'command') value.command(message.name) } }}
    onChange={content => { const next = ++version.current; setState(previous => previous ? { ...previous, content } : previous); send({ type: 'change', noteId: state.noteId, content, version: next }) }}
    onModeChange={mode => send({ type: 'mode', mode })}
    onNavigate={(noteId, offset) => send({ type: 'navigate', noteId, offset })}
    onPosition={position => send({ type: 'position', noteId: state.noteId, position })}
    onQuickSwitch={() => send({ type: 'quickSwitch' })}
    onEntityNavigate={(entityType, id) => send({ type: 'entity', entityType, id })}
    onExternal={url => send({ type: 'external', url })}
    extensions={extensions}
    onCreate={title => new Promise<NoteDocument>((resolve, reject) => { const requestId = nextBridgeRequestId(); requests.set(requestId, { resolve, reject }); send({ type: 'create', requestId, title }) })}
  /></>
}
createRoot(document.getElementById('root')!).render(<App />)
