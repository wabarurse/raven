import { useEffect, useMemo, useRef, useState } from 'react'
import type { EditorMode } from 'strata-editor'
import { ErrorBoundary } from 'react-error-boundary'
import { buildNoteIndex, noteExcerpt, quickSwitchNotes, useCreateNote, useUploadFile, attachmentMarkdown } from '@notes-engine'
import { closeNote, openNote, parseWorkspace, reorderTab, splitFromTab, travelNote } from '@notes-engine/workspace'
import { AttachmentCatalog } from '../../components/attachments/AttachmentCatalog'
import { NotesList } from './NotesList'
import { NotesEngine } from '../../components/NotesEngine'
import { ArrowLeft, ArrowRight, BookOpen, Braces, ChevronDown, FileText, List, MoreHorizontal, Network, PanelLeftOpen, PanelRightClose, Plus, Search, X } from 'lucide-react'
import { DropdownMenu, DropdownMenuTrigger, DropdownMenuContent, DropdownMenuItem, DropdownMenuSeparator } from '../../components/ui/dropdown-menu'
import { ScreenErrorFallback } from '../../components/ScreenErrorFallback'
import { useNotes } from '../../hooks/useNotes'
import { useLinksForEntity } from '../../hooks/useLinks'
import { exportNotePdf } from '../../lib/exportNotePdf'
import { useAppState } from '../../lib/appState'
import type { EditorPosition, EditorSurfaceHandle } from '../../components/notes/EditorSurface'
import { PaneResizeHandle } from '../../components/notes/PaneResizeHandle'

const WORKSPACE_KEY = 'twozero.notes.workspace'
/** DataTransfer type carried by a dragged tab. Deliberately NOT text/plain: CodeMirror would insert plain text on drop. */
const TAB_DRAG_TYPE = 'application/x-twozero-note-tab'
function readJson<T>(key: string, fallback: T): T { try { return JSON.parse(localStorage.getItem(key) ?? 'null') ?? fallback } catch { return fallback } }

export function NoteScreen() {
  const { selectedByView, setSelected, setActiveView } = useAppState()
  const { data: notes = [], isSuccess } = useNotes()
  const create = useCreateNote(), upload = useUploadFile()
  const input = useRef<HTMLInputElement>(null)
  const attachmentEditor = useRef<EditorSurfaceHandle | null>(null)
  const [reuse, setReuse] = useState(false), [attachmentQuery, setAttachmentQuery] = useState(''), [importing, setImporting] = useState(false)
  const pickAttachments = (handle: EditorSurfaceHandle | null) => { attachmentEditor.current = handle; input.current?.click() }
  const importFiles = async (files: File[]) => {
    const editor = attachmentEditor.current
    if (!editor || !files.length) return
    setImporting(true); setError('')
    const imported: string[] = [], failed: string[] = []
    for (const file of files) { try { imported.push(attachmentMarkdown(await upload.mutateAsync(file))) } catch { failed.push(file.name) } }
    if (editor.view.dom.isConnected && imported.length) editor.insert('\n' + imported.join('\n\n') + '\n')
    if (failed.length) setError('Could not import: ' + failed.join(', ') + '. Use Attach files to retry.')
    setImporting(false)
  }
  const [workspace, setWorkspace] = useState(() => parseWorkspace(localStorage.getItem(WORKSPACE_KEY)))
  const [modes, setModes] = useState<Record<string, EditorMode>>(() => readJson('twozero.notes.modes', {}))
  const [theme, setTheme] = useState<'dark' | 'light'>(() => localStorage.getItem('twozero.notes.theme') === 'light' ? 'light' : 'dark')
  const [inspector, setInspector] = useState(false)
  const [inspectorWidth, setInspectorWidth] = useState(() => Math.max(220, Math.min(480, Number(localStorage.getItem('twozero.notes.inspectorWidth')) || 280)))
  const [splitWidth, setSplitWidth] = useState(50)
  const [filesOpen, setFilesOpen] = useState(true)
  const [formatting, setFormatting] = useState(false)
  const [split, setSplit] = useState<string | undefined>()
  const [dragging, setDragging] = useState<string | undefined>()
  const [dropTab, setDropTab] = useState<{ id: string; side: 'before' | 'after' } | undefined>()
  const [overTabs, setOverTabs] = useState(false)
  const [quick, setQuick] = useState(false)
  const [query, setQuery] = useState('')
  const [quickIndex, setQuickIndex] = useState(0)
  useEffect(() => setQuickIndex(0), [query, quick])
  const [error, setError] = useState('')
  const mainHandle = useRef<EditorSurfaceHandle | null>(null)
  const splitHandle = useRef<EditorSurfaceHandle | null>(null)
  const flush = useRef<() => Promise<void>>(async () => {})
  const splitFlush = useRef<() => Promise<void>>(async () => {})
  const flushAll = () => Promise.all([flush.current(), splitFlush.current()]).then(() => {})
  const pendingJump = useRef<number | undefined>(undefined)
  const pendingSplitJump = useRef<number | undefined>(undefined)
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
      const mod = event.metaKey || event.ctrlKey
      if (!mod || event.defaultPrevented) return
      const key = event.key.toLowerCase()
      if (key === 'w' && workspace.active) { event.preventDefault(); void flushAll(); setWorkspace(w => closeNote(w, w.active!)) }
      else if (key === 'n') { event.preventDefault(); create.mutate({}, { onSuccess: note => navigate(note.id) }) }
      else if (event.ctrlKey && event.key === 'Tab') { event.preventDefault(); const at = workspace.tabs.indexOf(workspace.active ?? ''); const id = workspace.tabs[(at + (event.shiftKey ? -1 : 1) + workspace.tabs.length) % workspace.tabs.length]; if (id) navigate(id) }
      else if (key === '\\') { event.preventDefault(); setFilesOpen(value => !value) }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [workspace, create])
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
    if (id === workspace.active) { if (offset !== undefined) mainHandle.current?.jump(offset); return }
    pendingJump.current = offset
    setWorkspace(w => openNote(w, id))
  }
  const travel = (direction: 'back' | 'forward') => { void flush.current(); setWorkspace(w => travelNote(w, direction)) }
  const changeMode = (id: string, mode: EditorMode) => setModes(values => ({ ...values, [id]: mode }))
  const openGraph = () => {
    localStorage.setItem('twozero.graph.pending-focus', selectedNoteId ? 'note:' + selectedNoteId : '')
    setActiveView('graph')
  }
  // WAB-228: tabs are HTML5 drag sources. `dragging` mirrors the DataTransfer payload because Chromium
  // hides getData() until the drop; a drop event alone (no prior dragstart) still resolves through getData.
  const draggedTab = (event: React.DragEvent) => event.dataTransfer.types.includes(TAB_DRAG_TYPE) ? dragging || event.dataTransfer.getData(TAB_DRAG_TYPE) || undefined : undefined
  const endTabDrag = () => { setDragging(undefined); setDropTab(undefined); setOverTabs(false) }
  // A dragged tab takes the slot of the tab it lands on; the target shifts toward the dragged tab's old position.
  const slotSide = (id: string, target: string) => workspace.tabs.indexOf(id) > workspace.tabs.indexOf(target) ? 'before' as const : 'after' as const
  const tabUnder = (event: React.DragEvent) => (event.target as HTMLElement).closest<HTMLElement>('[data-tab]')?.dataset.tab
  const dragOverTabs = (event: React.DragEvent) => {
    const id = draggedTab(event); if (!id) return
    event.preventDefault(); event.dataTransfer.dropEffect = 'move'; setOverTabs(true)
    const target = tabUnder(event)
    const next = target && target !== id ? { id: target, side: slotSide(id, target) } : undefined
    setDropTab(prev => prev?.id === next?.id && prev?.side === next?.side ? prev : next)
  }
  const dropOnTabs = (event: React.DragEvent) => {
    const id = draggedTab(event); if (!id) return
    event.preventDefault(); event.stopPropagation()
    const target = tabUnder(event)
    if (target && target !== id) setWorkspace(w => reorderTab(w, id, target, slotSide(id, target)))
    endTabDrag()
  }
  const canSplitTab = (id: string) => workspace.tabs.length > 1 && id !== split
  const dragOverPanes = (event: React.DragEvent) => { const id = draggedTab(event); if (!id) return; event.preventDefault(); event.dataTransfer.dropEffect = canSplitTab(id) ? 'move' : 'none'; setOverTabs(false) }
  const dropOnPanes = (event: React.DragEvent) => {
    const id = draggedTab(event); if (!id) return
    event.preventDefault(); event.stopPropagation()
    endTabDrag()
    if (!canSplitTab(id)) return
    void flushAll()
    const result = splitFromTab(workspace, id, split)
    if (result.workspace !== workspace) setWorkspace(result.workspace)
    setSplit(result.split)
  }
  const savePosition = (id: string, position: EditorPosition) => { positions.current[id] = position; localStorage.setItem('twozero.notes.positions', JSON.stringify(positions.current)) }

  const renderEditor = (id: string, secondary = false) => {
    const note = notes.find(n => n.id === id)
    if (!note) return null
    const mode = modes[id] ?? 'live'
    return <div className="knowledge-note-pane">
      <div className="knowledge-note-navigation">
        {!secondary && <><button className="knowledge-icon" aria-label="Back" title="Navigate back" disabled={!workspace.back.length} onClick={() => travel('back')}><ArrowLeft size={16} /></button><button className="knowledge-icon" aria-label="Forward" title="Navigate forward" disabled={!workspace.forward.length} onClick={() => travel('forward')}><ArrowRight size={16} /></button></>}
        {secondary ? <select aria-label="Split note" className="knowledge-breadcrumb" value={id} onChange={e => setSplit(e.target.value)}>{notes.filter(n => n.id !== selectedNoteId).map(n => <option key={n.id} value={n.id}>{n.title}</option>)}</select> : <span className="knowledge-breadcrumb">{note.title.includes('/') && <span>{note.title.slice(0, note.title.lastIndexOf('/'))} / </span>}{note.title.split('/').at(-1)}</span>}
        <button className="knowledge-icon" title={mode === 'read' ? 'Click to edit (⌘E)' : 'Click to read (⌘E)'} aria-label={mode === 'read' ? 'Edit note' : 'Reading view'} onClick={() => changeMode(id, mode === 'read' ? 'live' : 'read')}>{mode === 'read' ? <FileText size={17} /> : <BookOpen size={17} />}</button>
        <DropdownMenu><DropdownMenuTrigger className="knowledge-icon" aria-label={secondary ? 'Split note options' : 'Note options'} title="More options"><MoreHorizontal size={18} /></DropdownMenuTrigger>
          <DropdownMenuContent align="end" className="knowledge-menu">
            <label className="knowledge-mode-label">View mode<select aria-label={secondary ? 'Split view mode' : 'View mode'} value={mode} onChange={e => changeMode(id, e.target.value as EditorMode)}><option value="live">Live preview</option><option value="source">Source</option><option value="read">Reading</option></select></label>
            <DropdownMenuItem disabled={mode === 'read' || importing} onSelect={() => pickAttachments((secondary ? splitHandle : mainHandle).current)}>Attach files…</DropdownMenuItem>
            <DropdownMenuItem disabled={mode === 'read'} onSelect={() => { attachmentEditor.current = (secondary ? splitHandle : mainHandle).current; setAttachmentQuery(''); setReuse(true) }}>Reuse attachment…</DropdownMenuItem>
            <DropdownMenuItem onSelect={() => setFormatting(!formatting)}><Braces size={15} />{formatting ? 'Hide formatting toolbar' : 'Show formatting toolbar'}</DropdownMenuItem>
            <DropdownMenuItem disabled={notes.length < 2} onSelect={() => setSplit(split ? undefined : notes.find(n => n.id !== selectedNoteId)?.id)}>Split right</DropdownMenuItem>
            <DropdownMenuItem onSelect={() => { setQuick(true); setQuery('') }}><Search size={15} />Quick switcher</DropdownMenuItem>
            <DropdownMenuSeparator />
            <DropdownMenuItem onSelect={openGraph}><Network size={15} />Open local graph</DropdownMenuItem>
            <DropdownMenuItem onSelect={() => setInspector(!inspector)}><List size={15} />Outline & links</DropdownMenuItem>
            <DropdownMenuSeparator />
            <DropdownMenuItem onSelect={() => { void (secondary ? splitFlush.current() : flush.current()).then(() => exportNotePdf({ ...note, content: (secondary ? splitHandle : mainHandle).current?.view.state.doc.toString() ?? note.content }, notes)) }}>Export PDF</DropdownMenuItem>
            <DropdownMenuItem onSelect={() => setTheme(theme === 'dark' ? 'light' : 'dark')}>{theme === 'dark' ? 'Light theme' : 'Dark theme'}</DropdownMenuItem>
          </DropdownMenuContent>
        </DropdownMenu>
        {secondary && <button className="knowledge-icon" aria-label="Close split" onClick={() => { void splitFlush.current(); setSplit(undefined) }}><X size={16} /></button>}
      </div>
      <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
        <div className="note-scroll-container flex min-h-0 flex-1 flex-col">
          <NotesEngine noteId={id} initialContent={note.content} mode={mode} theme={theme} toolbar={formatting} onModeChange={next => changeMode(id, next)}
            position={positions.current[id]} onPosition={position => savePosition(id, position)}
            onNavigateToNote={secondary ? (next, offset) => { void splitFlush.current(); if (next === split) { if (offset !== undefined) splitHandle.current?.jump(offset) } else { pendingSplitJump.current = offset; setSplit(next) } } : navigate}
            onReady={(handle, save) => { if (secondary) { splitFlush.current = save; splitHandle.current = handle; if (pendingSplitJump.current !== undefined) { handle.jump(pendingSplitJump.current); pendingSplitJump.current = undefined } }; if (!secondary) { mainHandle.current = handle; flush.current = save; if (pendingJump.current !== undefined) { handle.jump(pendingJump.current); pendingJump.current = undefined } } }} />
        </div>
      </ErrorBoundary>
    </div>
  }

  return <div className={'knowledge-workspace knowledge-theme-' + theme}>
    <input ref={input} type="file" aria-label="Attach images or PDFs" accept="image/*,application/pdf" multiple hidden onChange={event => { const files = Array.from(event.target.files ?? []); event.target.value = ''; void importFiles(files) }} />
    {reuse && <div className="knowledge-dialog-backdrop" onMouseDown={() => setReuse(false)}><div role="dialog" aria-label="Reuse attachment" className="knowledge-dialog" onMouseDown={e => e.stopPropagation()}><h2>Reuse attachment</h2><input autoFocus aria-label="Search attachments" placeholder="Search attachments…" value={attachmentQuery} onChange={e => setAttachmentQuery(e.target.value)} /><AttachmentCatalog query={attachmentQuery} onInsert={file => { attachmentEditor.current?.insert('\n' + attachmentMarkdown(file) + '\n'); setReuse(false) }} /><button onClick={() => setReuse(false)}>Cancel</button></div></div>}
    {filesOpen && <NotesList selectedNoteId={selectedNoteId} onSelect={navigate} onCollapse={() => setFilesOpen(false)} />}
    <div className="knowledge-main">
      {importing && <p role="status">Importing attachments…</p>}{error && !quick && <p role="alert">{error}</p>}
      <div className="knowledge-tab-bar">
        {!filesOpen && <button className="knowledge-icon knowledge-reopen" aria-label="Open file explorer" onClick={() => setFilesOpen(true)}><PanelLeftOpen size={17} /></button>}
        <div className="knowledge-tabs" role="tablist" aria-label="Open notes" onDragOver={dragOverTabs} onDragLeave={event => { if (!event.currentTarget.contains(event.relatedTarget as Node | null)) { setDropTab(undefined); setOverTabs(false) } }} onDrop={dropOnTabs}>
          {workspace.tabs.map(id => notes.find(note => note.id === id)).filter(note => !!note).map(note => <div key={note.id} data-tab={note.id} draggable className={'knowledge-tab ' + (note.id === selectedNoteId ? 'is-active' : '') + (note.id === dragging ? ' is-dragging' : '') + (dropTab?.id === note.id ? ' is-drop-' + dropTab.side : '')}
            onDragStart={event => { event.dataTransfer.setData(TAB_DRAG_TYPE, note.id); event.dataTransfer.effectAllowed = 'move'; setDragging(note.id) }} onDragEnd={endTabDrag}>
            <button role="tab" aria-selected={note.id === selectedNoteId} draggable onClick={() => navigate(note.id)}><FileText size={13} /><span>{note.title.split('/').at(-1)}</span></button>
            <button aria-label={'Close ' + note.title} className="knowledge-tab-close" onClick={() => { void flush.current(); setWorkspace(w => closeNote(w, note.id)) }}><X size={13} /></button>
          </div>)}
        </div>
        <button className="knowledge-icon" aria-label="New tab" title="New note in a tab" onClick={() => create.mutate({}, { onSuccess: note => navigate(note.id) })}><Plus size={18} /></button>
        <button className="knowledge-icon" aria-label="Quick switcher" title="Quick switcher (⌘O)" onClick={() => { setQuick(true); setQuery('') }}><ChevronDown size={16} /></button>
        <div className="knowledge-tab-space" />
        <button className="knowledge-icon" aria-label="Local graph" title="Local graph" onClick={openGraph}><Network size={17} /></button>
        <button className="knowledge-icon" aria-label="Outline & links" title="Toggle right sidebar" aria-pressed={inspector} onClick={() => setInspector(!inspector)}><PanelRightClose size={17} /></button>
      </div>
      <div className="knowledge-pane-group flex min-h-0 flex-1 overflow-hidden" style={split && split !== selectedNoteId ? { '--note-pane-width': splitWidth + '%' } as React.CSSProperties : undefined} onDragOver={dragOverPanes} onDrop={dropOnPanes}>
        {dragging && !overTabs && selectedNote && canSplitTab(dragging) && <div className="knowledge-drop-zone" data-testid="tab-drop-zone"><div><span>Drop to open in split pane</span></div></div>}
        {selectedNote ? renderEditor(selectedNote.id) : <div className="knowledge-empty"><FileText size={40} strokeWidth={1} /><h2>No file is open</h2><button onClick={() => create.mutate({}, { onSuccess: note => navigate(note.id) })}>Create a new note</button><button onClick={() => { setQuick(true); setQuery('') }}>Open a note <kbd>⌘ O</kbd></button></div>}
        {split && split !== selectedNoteId && <div className="knowledge-split flex min-w-0 flex-1 border-l border-neutral-700"><PaneResizeHandle label="Resize split pane" value={splitWidth} min={25} max={75} percentage onChange={setSplitWidth} />{renderEditor(split, true)}</div>}
        {inspector && selectedNote && <aside aria-label="Note inspector" className="knowledge-inspector" style={{ width: inspectorWidth }}>
          <PaneResizeHandle label="Resize note inspector" value={inspectorWidth} reverse onChange={next => { setInspectorWidth(next); localStorage.setItem('twozero.notes.inspectorWidth', String(next)) }} />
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
      <footer className="knowledge-status"><span>{selectedNote ? index.references.filter(ref => ref.targetId === selectedNote.id).length : 0} backlinks</span><span>{selectedNote ? modes[selectedNote.id] === 'source' ? 'Source mode' : modes[selectedNote.id] === 'read' ? 'Reading' : 'Live Preview' : ''}</span><span>{selectedNote?.content.trim().split(/\s+/).filter(Boolean).length ?? 0} words</span><span>{selectedNote?.content.length ?? 0} characters</span></footer>
    </div>
    {quick && <div className="knowledge-quick-backdrop" onMouseDown={() => setQuick(false)}>
      <div role="dialog" aria-label="Quick switcher" className="knowledge-quick" onMouseDown={e => e.stopPropagation()}>
        <div className="knowledge-quick-input"><input aria-label="Find or create a note" role="combobox" aria-expanded="true" aria-controls="note-suggestions" aria-activedescendant={'note-suggestion-' + quickIndex} autoFocus value={query} onChange={e => { setQuickIndex(0); setQuery(e.target.value) }} placeholder="Find or create a note..." onKeyDown={e => {
          const results = quickSwitchNotes(index, query).slice(0, 50)
          if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); setQuickIndex(i => Math.max(0, Math.min(results.length - 1, i + (e.key === 'ArrowDown' ? 1 : -1)))) }
          if (e.key === 'Enter') { e.preventDefault(); const note = results[quickIndex] ?? results[0]; if ((e.shiftKey || !note) && query.trim()) create.mutate({ title: query }, { onSuccess: note => { navigate(note.id); setQuick(false) } }); else if (note) { navigate(note.id); setQuick(false) } }
        }} /><button className="knowledge-icon" aria-label="Close quick switcher" onClick={() => setQuick(false)}><X size={15} /></button></div>
        <div id="note-suggestions" role="listbox" className="knowledge-quick-results">{quickSwitchNotes(index, query).slice(0, 50).map((note, i) => <button id={'note-suggestion-' + i} key={note.id} role="option" aria-selected={i === quickIndex} className={i === quickIndex ? 'is-active' : ''} ref={node => { if (i === quickIndex) node?.scrollIntoView({ block: 'nearest' }) }} onMouseMove={() => setQuickIndex(i)} onClick={() => { navigate(note.id); setQuick(false) }}>{note.title}</button>)}</div>
        {query.trim() && !quickSwitchNotes(index, query).length && <button className="knowledge-quick-create" onClick={() => create.mutate({ title: query }, { onSuccess: note => { navigate(note.id); setQuick(false) }, onError: () => setError('Could not create note. Please retry.') })}>Create “{query}”</button>}
        <footer><span>↑↓ to navigate</span><span>↵ to open</span><span>shift ↵ to create</span><span>esc to dismiss</span></footer>
        {error && <p role="alert">{error}</p>}
      </div>
    </div>}
  </div>
}
