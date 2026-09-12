import { useEffect, useMemo, useRef, useState } from 'react'
import type { EditorMode } from 'strata-editor'
import { ErrorBoundary } from 'react-error-boundary'
import { buildNoteIndex, noteExcerpt, quickSwitchNotes, useCreateNote } from '@notes-engine'
import { closeNote, openNote, parseWorkspace, travelNote } from '@notes-engine/workspace'
import { NotesList } from './NotesList'
import { NotesEngine } from '../../components/NotesEngine'
import { FeatureShell } from '../../components/FeatureShell'
import { ScreenErrorFallback } from '../../components/ScreenErrorFallback'
import { useNotes, useUpdateNote } from '../../hooks/useNotes'
import { useLinksForEntity } from '../../hooks/useLinks'
import { exportNotePdf } from '../../lib/exportNotePdf'
import { useAppState } from '../../lib/appState'
import type { EditorPosition, EditorSurfaceHandle } from '../../components/notes/EditorSurface'

const WORKSPACE_KEY = 'twozero.notes.workspace'
function readJson<T>(key: string, fallback: T): T { try { return JSON.parse(localStorage.getItem(key) ?? 'null') ?? fallback } catch { return fallback } }

function NoteTitle({ id, title, beforeSave }: { id: string; title: string; beforeSave: () => Promise<void> }) {
  const [draft, setDraft] = useState(title)
  const [editing, setEditing] = useState(false)
  const [error, setError] = useState('')
  const update = useUpdateNote()
  useEffect(() => { if (!editing) setDraft(title) }, [title, editing])
  return <><input aria-label="Note title" className="w-full bg-transparent px-6 pt-5 pb-3 text-2xl font-semibold outline-none"
    value={draft} placeholder="Note title" onFocus={() => setEditing(true)} onChange={event => setDraft(event.target.value)}
    onBlur={async () => { try { if (draft !== title) { await beforeSave(); await update.mutateAsync({ id, body: { title: draft } }) }; setEditing(false); setError('') } catch { setError('Could not rename this note. Please retry.') } }}
    onKeyDown={event => { if (event.key === 'Enter') event.currentTarget.blur() }} />{error && <p role="alert" className="px-6 text-sm text-red-300">{error}</p>}</>
}

export function NoteScreen() {
  const { selectedByView, setSelected, setActiveView } = useAppState()
  const { data: notes = [], isSuccess } = useNotes()
  const create = useCreateNote()
  const [workspace, setWorkspace] = useState(() => parseWorkspace(localStorage.getItem(WORKSPACE_KEY)))
  const [modes, setModes] = useState<Record<string, EditorMode>>(() => readJson('twozero.notes.modes', {}))
  const [theme, setTheme] = useState<'dark' | 'light'>(() => localStorage.getItem('twozero.notes.theme') === 'light' ? 'light' : 'dark')
  const [inspector, setInspector] = useState(false)
  const [split, setSplit] = useState<string | undefined>()
  const [quick, setQuick] = useState(false)
  const [query, setQuery] = useState('')
  const [error, setError] = useState('')
  const mainHandle = useRef<EditorSurfaceHandle | null>(null)
  const flush = useRef<() => Promise<void>>(async () => {})
  const splitFlush = useRef<() => Promise<void>>(async () => {})
  const flushAll = () => Promise.all([flush.current(), splitFlush.current()]).then(() => {})
  const pendingJump = useRef<number | undefined>(undefined)
  const positions = useRef<Record<string, EditorPosition>>(readJson('twozero.notes.positions', {}))
  const selectedNoteId = workspace.active
  const selectedNote = notes.find(n => n.id === selectedNoteId)
  const index = useMemo(() => buildNoteIndex(notes), [notes])
  const related = useLinksForEntity('note', selectedNoteId ?? '', { enabled: inspector, throwOnError: false })
  const syncingSelection = useRef<string | undefined>(undefined)

  useEffect(() => {
    if (!isSuccess) return
    const external = selectedByView.notes
    if (external && external !== workspace.active && external !== syncingSelection.current && notes.some(n => n.id === external)) setWorkspace(w => openNote(w, external))
    else if (!external && workspace.active && notes.some(n => n.id === workspace.active)) setSelected('notes', workspace.active)
  }, [selectedByView.notes, isSuccess])
  useEffect(() => {
    localStorage.setItem(WORKSPACE_KEY, JSON.stringify(workspace))
    syncingSelection.current = workspace.active
    setSelected('notes', workspace.active)
  }, [workspace])
  useEffect(() => { localStorage.setItem('twozero.notes.modes', JSON.stringify(modes)) }, [modes])
  useEffect(() => { localStorage.setItem('twozero.notes.theme', theme) }, [theme])
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.defaultPrevented) return
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'o') { event.preventDefault(); setQuick(true); setQuery('') }
      if (event.key === 'Escape') setQuick(false)
    }
    window.addEventListener('keydown', onKey); return () => window.removeEventListener('keydown', onKey)
  }, [])

  const navigate = (id: string, offset?: number) => {
    if (!id) { setWorkspace(w => closeNote(w, w.active ?? '')); return }
    void flush.current()
    pendingJump.current = offset
    if (id === workspace.active) { if (offset !== undefined) mainHandle.current?.jump(offset); return }
    setWorkspace(w => openNote(w, id))
  }
  const travel = (direction: 'back' | 'forward') => { void flush.current(); setWorkspace(w => travelNote(w, direction)) }
  const changeMode = (id: string, mode: EditorMode) => setModes(values => ({ ...values, [id]: mode }))
  const openGraph = () => {
    localStorage.setItem('twozero.graph.pending-focus', selectedNoteId ? 'note:' + selectedNoteId : '')
    setActiveView('graph')
  }
  const savePosition = (id: string, position: EditorPosition) => { positions.current[id] = position; localStorage.setItem('twozero.notes.positions', JSON.stringify(positions.current)) }

  const renderEditor = (id: string, secondary = false) => {
    const note = notes.find(n => n.id === id)
    if (!note) return null
    const mode = modes[id] ?? 'live'
    return <div className="flex min-w-0 min-h-0 flex-1 flex-col" style={{ background: theme === 'dark' ? '#1e1e24' : '#fff', color: theme === 'dark' ? '#e5e5e5' : '#24242b' }}>
      <div className="flex items-center gap-2 border-b border-neutral-700/40 px-3 py-2 text-xs">
        {secondary && <select aria-label="Split note" className="min-w-0 flex-1 bg-transparent" value={id} onChange={e => setSplit(e.target.value)}>{notes.filter(n => n.id !== selectedNoteId).map(n => <option key={n.id} value={n.id}>{n.title}</option>)}</select>}
        <select aria-label={secondary ? 'Split view mode' : 'View mode'} className="rounded border border-neutral-600/50 bg-transparent p-1" value={mode} onChange={e => changeMode(id, e.target.value as EditorMode)}>
          <option value="live">Live preview</option><option value="source">Source</option><option value="read">Reading</option>
        </select>
        {secondary && <button onClick={() => { void splitFlush.current(); setSplit(undefined) }}>Close split</button>}
      </div>
      <NoteTitle key={id} id={id} title={note.title} beforeSave={flushAll} />
      <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
        <div className="note-scroll-container flex min-h-0 flex-1 flex-col">
          <NotesEngine noteId={id} initialContent={note.content} mode={mode} theme={theme} onModeChange={next => changeMode(id, next)}
            position={positions.current[id]} onPosition={position => savePosition(id, position)}
            onNavigateToNote={secondary ? (next) => setSplit(next) : navigate}
            onReady={(handle, save) => { if (secondary) splitFlush.current = save; else { mainHandle.current = handle; flush.current = save; if (pendingJump.current !== undefined) { handle.jump(pendingJump.current); pendingJump.current = undefined } } }} />
        </div>
      </ErrorBoundary>
    </div>
  }

  return <FeatureShell list={<NotesList selectedNoteId={selectedNoteId} onSelect={navigate} />}>
    <div className="flex min-w-0 flex-1 flex-col overflow-hidden">
      <div className="flex shrink-0 flex-wrap items-center gap-2 border-b border-neutral-800 px-3 py-2 text-xs text-neutral-300">
        <button onClick={() => travel('back')} disabled={!workspace.back.length} className="rounded px-2 py-1 disabled:opacity-30">Back</button>
        <button onClick={() => travel('forward')} disabled={!workspace.forward.length} className="rounded px-2 py-1 disabled:opacity-30">Forward</button>
        <button onClick={() => { setQuick(true); setQuery('') }} className="rounded px-2 py-1">Quick switcher</button>
        <button onClick={() => setSplit(split ? undefined : notes.find(n => n.id !== selectedNoteId)?.id)} disabled={notes.length < 2} className="rounded px-2 py-1 disabled:opacity-30">Split right</button>
        <button onClick={() => setInspector(!inspector)} aria-pressed={inspector} className="rounded px-2 py-1">Outline & links</button>
        <button onClick={openGraph} className="rounded px-2 py-1">Local graph</button>
        <button onClick={() => setTheme(theme === 'dark' ? 'light' : 'dark')} className="rounded px-2 py-1">{theme === 'dark' ? 'Light theme' : 'Dark theme'}</button>
        {selectedNote && <button onClick={async () => { await flush.current(); await exportNotePdf({ ...selectedNote, content: mainHandle.current?.view.state.doc.toString() ?? selectedNote.content }, notes) }} className="ml-auto rounded px-2 py-1">Export PDF</button>}
      </div>
      <div className="flex shrink-0 overflow-x-auto border-b border-neutral-800" role="tablist" aria-label="Open notes">
        {workspace.tabs.map(id => notes.find(note => note.id === id)).filter(note => !!note).map(note => <div key={note.id} className={'flex items-center border-r border-neutral-800 text-xs ' + (note.id === selectedNoteId ? 'bg-neutral-800 text-neutral-100' : 'text-neutral-400')}>
          <button role="tab" aria-selected={note.id === selectedNoteId} onClick={() => navigate(note.id)} className="max-w-48 truncate px-3 py-2">{note.title}</button>
          <button aria-label={'Close ' + note.title} onClick={() => { void flush.current(); setWorkspace(w => closeNote(w, note.id)) }} className="px-2 py-2">×</button>
        </div>)}
      </div>
      <div className="flex min-h-0 flex-1 overflow-hidden">
        {selectedNote ? renderEditor(selectedNote.id) : <div className="flex flex-1 items-center justify-center text-sm text-neutral-500">Select a note or create one</div>}
        {split && split !== selectedNoteId && <div className="flex min-w-0 flex-1 border-l border-neutral-700">{renderEditor(split, true)}</div>}
        {inspector && selectedNote && <aside aria-label="Note inspector" className="w-64 shrink-0 overflow-y-auto border-l border-neutral-800 p-4 text-xs text-neutral-400">
          <h3 className="mb-2 font-semibold text-neutral-200">Outline</h3>
          {(index.metadata.get(selectedNote.id)?.headings ?? []).map(h => <button key={h.from} className="block w-full py-1.5 text-left hover:text-neutral-100" style={{ paddingLeft: (h.level - 1) * 10 }} onClick={() => mainHandle.current?.jump(h.from)}>{h.title}</button>)}
          <h3 className="mt-5 mb-2 font-semibold text-neutral-200">Tags</h3><p>{index.metadata.get(selectedNote.id)?.tags.map(t => '#' + t).join(' ') || 'No tags'}</p>
          <h3 className="mt-5 mb-2 font-semibold text-neutral-200">Aliases</h3><p>{index.metadata.get(selectedNote.id)?.aliases.join(', ') || 'No aliases'}</p>
          {(['Backlinks', 'Outgoing links'] as const).map(label => <section key={label}><h3 className="mt-5 mb-2 font-semibold text-neutral-200">{label}</h3>
            {index.references.filter(ref => label === 'Backlinks' ? ref.targetId === selectedNote.id : ref.sourceId === selectedNote.id).map((ref, i) => {
              const id = label === 'Backlinks' ? ref.sourceId : ref.targetId, note = notes.find(n => n.id === id)
              return <button key={i} disabled={!id} className="mb-2 block w-full rounded bg-neutral-800/40 p-2 text-left disabled:opacity-50" onClick={() => id && navigate(id, label === 'Backlinks' ? ref.from : ref.destination)}><strong>{note?.title ?? ref.target}</strong><p className="mt-1 text-neutral-500">{noteExcerpt(notes.find(n => n.id === ref.sourceId)?.content ?? '', ref.from)}</p></button>
            })}
          </section>)}
          <h3 className="mt-5 mb-2 font-semibold text-neutral-200">Unlinked mentions</h3>
          {notes.filter(n => n.id !== selectedNote.id && n.content.toLocaleLowerCase().includes(selectedNote.title.toLocaleLowerCase()) && !index.references.some(r => r.sourceId === n.id && r.targetId === selectedNote.id)).map(n => <button key={n.id} onClick={() => navigate(n.id, n.content.toLocaleLowerCase().indexOf(selectedNote.title.toLocaleLowerCase()))} className="block py-1">{n.title}</button>)}
          <h3 className="mt-5 mb-2 font-semibold text-neutral-200">Related items</h3>
          {related.isError && <p role="status">Related items are unavailable offline.</p>}
          {(related.data ?? []).map(link => { const id = link.entityAId === selectedNote.id ? link.entityBId : link.entityAId; const note = notes.find(n => n.id === id); return <button key={link.id} onClick={() => note && navigate(note.id)} className="block py-1">{note?.title ?? id.slice(0, 8)}</button> })}
        </aside>}
      </div>
    </div>
    {quick && <div className="fixed inset-0 z-50 flex items-start justify-center bg-black/65 pt-24" onMouseDown={() => setQuick(false)}>
      <div role="dialog" aria-label="Quick switcher" className="w-[min(560px,90vw)] rounded-xl border border-neutral-700 bg-neutral-900 p-3 text-neutral-200 shadow-2xl" onMouseDown={e => e.stopPropagation()}>
        <input aria-label="Find or create a note" autoFocus value={query} onChange={e => setQuery(e.target.value)} className="w-full border-b border-neutral-700 bg-transparent p-3 outline-none" placeholder="Find or create a note…" onKeyDown={e => { if (e.key === 'Enter') { const first = quickSwitchNotes(index, query)[0]; if (first) { navigate(first.id); setQuick(false) } } }} />
        <div className="max-h-80 overflow-y-auto">{quickSwitchNotes(index, query).slice(0, 50).map(note => <button key={note.id} className="block w-full rounded p-3 text-left hover:bg-neutral-800" onClick={() => { navigate(note.id); setQuick(false) }}>{note.title}</button>)}</div>
        {query.trim() && <button className="w-full border-t border-neutral-700 p-3 text-left text-violet-300" onClick={async () => { try { const note = await create.mutateAsync({ title: query }); navigate(note.id); setQuick(false) } catch { setError('Could not create note. Please retry.') } }}>Create “{query}”</button>}
        {error && <p role="alert">{error}</p>}
      </div>
    </div>}
  </FeatureShell>
}
