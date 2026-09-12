import { useEffect, useMemo, useRef, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { EditorSurface, type EditorSurfaceHandle } from './EditorSurface'
import type { EditorInbound, EditorOutbound, EditorStateMessage } from '@notes-engine/editorBridge'
import type { NoteDocument } from '@notes-engine/knowledge'
import { fileEmbedPreviewExtension } from '@notes-engine/fileEmbedPreviewExtension'
import { resolveFileUrl } from '@notes-engine/fileUrls'
import { ViewPlugin } from '@codemirror/view'

declare global { interface Window { ReactNativeWebView?: { postMessage: (message: string) => void } } }
const send = (message: EditorOutbound) => window.ReactNativeWebView?.postMessage(JSON.stringify(message))
const requests = new Map<string, { resolve: (note: NoteDocument) => void; reject: (error: Error) => void }>()
function App() {
  const [state, setState] = useState<EditorStateMessage | null>(null)
  const current = useRef(state); current.current = state
  const version = useRef(0)
  const queued = useRef<EditorInbound[]>([])
  const handle = useRef<EditorSurfaceHandle | null>(null)
  const mediaExtension = useRef(ViewPlugin.define(view => {
    const refresh = () => view.requestMeasure({ read: () => undefined, write: () => {
      for (const image of view.dom.querySelectorAll<HTMLImageElement>('img')) {
        const original = image.dataset.originalUrl ?? image.getAttribute('src') ?? ''
        image.dataset.originalUrl = original
        const local = current.current?.media?.[original]
        if (local && image.getAttribute('src') !== local) image.src = local
      }
    } })
    refresh()
    return { update: refresh }
  }))
  useEffect(() => {
    const listener = (event: MessageEvent) => {
      let message: EditorInbound
      try { message = JSON.parse(event.data) } catch { return }
      if (message.type === 'state') {
        setState(previous => {
          const content = message.noteId === previous?.noteId && message.version < version.current ? previous.content : message.content
          if (message.noteId !== previous?.noteId) version.current = message.version
          else version.current = Math.max(version.current, message.version)
          return { ...message, content }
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
  const extensions = useMemo(() => [mediaExtension.current, ...(state?.mode === 'source' ? [] : [fileEmbedPreviewExtension(state?.baseUrl ?? '', { resolve: url => state?.media?.[url] ?? resolveFileUrl(url, state?.baseUrl ?? '') })])], [state?.mode, state?.media, state?.baseUrl])
  if (!state) return <div className="mobile-editor-loading">Opening note…</div>
  return <EditorSurface key={state.noteId} noteId={state.noteId} content={state.content} notes={state.notes} mode={state.mode} theme={state.theme}
    title={state.title} onRename={title => send({ type: 'rename', title })}
    position={state.position} onReady={value => { handle.current = value; for (const message of queued.current.splice(0)) { if (message.type === 'jump') value.jump(message.offset); else if (message.type === 'insert') value.insert(message.text); else if (message.type === 'command') value.command(message.name) } }}
    onChange={content => { const next = ++version.current; setState(previous => previous ? { ...previous, content } : previous); send({ type: 'change', noteId: state.noteId, content, version: next }) }}
    onModeChange={mode => send({ type: 'mode', mode })}
    onNavigate={(noteId, offset) => send({ type: 'navigate', noteId, offset })}
    onPosition={position => send({ type: 'position', noteId: state.noteId, position })}
    onQuickSwitch={() => send({ type: 'quickSwitch' })}
    onEntityNavigate={(entityType, id) => send({ type: 'entity', entityType, id })}
    onExternal={url => send({ type: 'external', url })}
    extensions={extensions}
    onCreate={title => new Promise<NoteDocument>((resolve, reject) => { const requestId = crypto.randomUUID(); requests.set(requestId, { resolve, reject }); send({ type: 'create', requestId, title }) })}
  />
}
createRoot(document.getElementById('root')!).render(<App />)
