import { useEffect, useMemo, useState } from 'react'
import { ArrowLeft, ExternalLink, Link, Maximize, Network, PanelLeftOpen, RotateCcw, SlidersHorizontal, X } from 'lucide-react'
import { NotesList } from '../notes/NotesList'
import { Graph, buildGraph, normalizeGraphSettings, parseGraphViews, type GraphSettings, type SavedGraph } from '@graph'
import { buildNoteIndex, noteAttachmentReferences, useFiles, useCreateNote } from '@notes-engine'
import { useLinks } from '../../hooks/useLinks'
import { useNotes } from '../../hooks/useNotes'
import { useHnotes } from '@hnote-engine'
import { useAppState } from '../../lib/appState'
import { openGraphLink } from '../../lib/openShareLink'
import { copySubgraphLink } from '../../lib/copyShareLink'
import type { EntityType, Note } from '../../lib/api/types'

const KEY = 'twozero.saved-graphs'
function loadSettings() {
  let value: unknown
  try { value = JSON.parse(localStorage.getItem('twozero.graph.settings') ?? 'null') } catch { value = null }
  const settings = normalizeGraphSettings(value)
  const focus = localStorage.getItem('twozero.graph.pending-focus')
  return focus ? { ...settings, scope: 'notes' as const, focus, orphans: true, query: '' } : settings
}
export function GraphScreen() {
  const [settings, setSettings] = useState(loadSettings)
  const [controls, setControls] = useState(true)
  const [filesOpen, setFilesOpen] = useState(true)
  const [saved, setSaved] = useState<SavedGraph[]>(() => parseGraphViews(localStorage.getItem(KEY)))
  const [active, setActive] = useState<string | null>(null)
  const [resetToken, setResetToken] = useState(0)
  // WAB-251: the right-click menu on a note node, at the pointer.
  const [menu, setMenu] = useState<{ x: number; y: number; note: Note } | null>(null)
  const { openEntity, setActiveView } = useAppState()
  const create = useCreateNote()
  const { data: links = [], isError: linksError } = useLinks({ enabled: settings.scope === 'all', throwOnError: false })
  const { data: notes = [] } = useNotes()
  const { data: hnotes = [], isError: hnotesError } = useHnotes({ enabled: settings.scope === 'all', throwOnError: false })
  const { data: files = [] } = useFiles()
  const index = useMemo(() => buildNoteIndex(notes), [notes])
  const partial = settings.scope === 'all' && (linksError || hnotesError)
  useEffect(() => { localStorage.removeItem('twozero.graph.pending-focus') }, [])
  useEffect(() => { localStorage.setItem(KEY, JSON.stringify(saved)) }, [saved])
  useEffect(() => { localStorage.setItem('twozero.graph.settings', JSON.stringify(settings)) }, [settings])
  useEffect(() => {
    if (!menu) return
    // Any press elsewhere or Escape dismisses the node menu, as a native one would.
    const dismiss = (event: Event) => { if (!(event.target instanceof Element && event.target.closest('.knowledge-context-menu'))) setMenu(null) }
    const key = (event: KeyboardEvent) => { if (event.key === 'Escape') setMenu(null) }
    document.addEventListener('pointerdown', dismiss, true)
    document.addEventListener('keydown', key)
    return () => { document.removeEventListener('pointerdown', dismiss, true); document.removeEventListener('keydown', key) }
  }, [menu])
  const patch = (change: Partial<GraphSettings>) => {
    const next = { ...settings, ...change }
    setSettings(next)
    if (active) setSaved(views => views.map(view => view.id === active ? { ...view, settings: next } : view))
  }
  const graph = useMemo(() => buildGraph([
    ...files.map(file => ({ type: 'file', id: file.id, label: file.name })),
    ...notes.map(note => ({ type: 'note', id: note.id, label: note.title, tags: index.metadata.get(note.id)?.tags })),
    ...hnotes.map(note => ({ type: 'hnote', id: note.id, label: note.title ?? 'Untitled' })),
  ], links, [...index.references, ...noteAttachmentReferences(notes, files)], settings), [files, notes, hnotes, links, index, settings])

  function open(id: string) {
    const colon = id.indexOf(':'), type = id.slice(0, colon), target = id.slice(colon + 1)
    if (type === 'tag') { patch({ query: 'tag:' + target }); return }
    if (type === 'missing') { void create.mutateAsync({ title: target }).then(note => openEntity('note', note.id)); return }
    openEntity(type as EntityType, target)
  }
  // Only a note has a subgraph page: a tag, attachment or unresolved target gets no menu.
  function nodeMenu(id: string, event: MouseEvent) {
    const note = id.startsWith('note:') ? notes.find(n => n.id === id.slice(5)) : undefined
    setMenu(note ? { x: event.clientX, y: event.clientY, note } : null)
  }
  const checkbox = (key: keyof GraphSettings, label: string) => <label className="knowledge-graph-toggle" key={key}>{label}<input className="knowledge-switch" type="checkbox" checked={!!settings[key]} onChange={e => patch({ [key]: e.target.checked })} /></label>
  const slider = (key: 'depth' | 'labels' | 'nodeSize' | 'linkWidth' | 'repel', label: string, min: number, max: number, step: number) => <label className="knowledge-graph-slider">{label}<div><output>{settings[key].toFixed(key === 'depth' || key === 'repel' ? 0 : 2)}</output><input type="range" aria-label={label} min={min} max={max} step={step} value={settings[key]} onChange={e => patch({ [key]: Number(e.target.value) })} /></div></label>

  return <div className="knowledge-workspace knowledge-theme-dark">
    {filesOpen && <NotesList selectedNoteId={settings.focus.replace(/^note:/, '')} onSelect={id => openEntity('note', id)} onCollapse={() => setFilesOpen(false)} />}
    <div className="knowledge-main">
      <div className="knowledge-tab-bar">
        {!filesOpen && <button className="knowledge-icon knowledge-reopen" aria-label="Open file explorer" onClick={() => setFilesOpen(true)}><PanelLeftOpen size={17} /></button>}
        <div className="knowledge-tab is-active"><button role="tab" aria-selected="true"><Network size={14} /><span>{settings.focus ? 'Local graph' : 'Graph view'}</span></button><button className="knowledge-tab-close" aria-label="Close graph" onClick={() => setActiveView('notes')}><X size={13} /></button></div><div className="knowledge-tab-space" />
      </div>
      <header className="knowledge-note-navigation"><button className="knowledge-icon" aria-label="Back to note" onClick={() => setActiveView('notes')}><ArrowLeft size={16} /></button><span className="knowledge-breadcrumb">{settings.focus ? 'Local graph' : 'Graph view'}</span><button className="knowledge-icon" title="Recenter" aria-label="Recenter" onClick={() => setResetToken(value => value + 1)}><Maximize size={16} /></button><button className="knowledge-icon" title="Open the read-only graph — note names are hidden" aria-label="Open in browser" onClick={() => openGraphLink()}><ExternalLink size={16} /></button><button className="knowledge-icon" title="Graph settings" aria-label="Graph settings" aria-expanded={controls} onClick={() => setControls(!controls)}><SlidersHorizontal size={16} /></button></header>
      {partial && <p role="status" className="px-4 py-2 text-xs text-amber-200">Some online items are unavailable. Local note links remain available.</p>}
      <div className="knowledge-graph-canvas">
        {graph.nodes.length ? <Graph nodes={graph.nodes} links={graph.links} display={settings} resetToken={resetToken} onNodeClick={open} onNodeRightClick={nodeMenu} /> : <div className="knowledge-empty">{settings.query || settings.scope === 'notes' ? 'No notes match these graph filters.' : 'No linked items yet. Link items to see them in the graph.'}</div>}
        {controls && <aside className="knowledge-graph-settings" aria-label="Graph settings">
          <div className="knowledge-graph-settings-actions"><button className="knowledge-icon" aria-label="Restore default settings" title="Restore default settings" onClick={() => { patch(normalizeGraphSettings({ scope: settings.scope, orphans: settings.scope === 'notes' })); setResetToken(n => n + 1) }}><RotateCcw size={15} /></button><button className="knowledge-icon" aria-label="Close graph settings" onClick={() => setControls(false)}><X size={16} /></button></div>
        <details open><summary className="cursor-pointer py-2 font-semibold">Filters</summary>
          <select aria-label="Graph scope" className="mb-2 w-full rounded bg-neutral-800 p-2" value={settings.scope} onChange={e => patch({ scope: e.target.value as GraphSettings['scope'], focus: '', orphans: e.target.value === 'notes' })}><option value="all">All TwoZero items</option><option value="notes">Notes</option></select>
          <input aria-label="Search graph" placeholder="Search files..." className="mb-2 w-full rounded bg-neutral-800 p-2" value={settings.query} onChange={e => patch({ query: e.target.value })} />
          <select aria-label="Local graph focus" className="mb-2 w-full rounded bg-neutral-800 p-2" value={settings.focus} onChange={e => patch({ focus: e.target.value })}><option value="">Global graph</option>{notes.map(n => <option key={n.id} value={'note:' + n.id}>{n.title}</option>)}</select>
          {settings.focus && <>{slider('depth', 'Depth', 1, 5, 1)}{checkbox('incoming', 'Incoming links')}{checkbox('outgoing', 'Outgoing links')}{checkbox('neighbors', 'Neighbor links')}</>}
          {checkbox('orphans', 'Orphans')}{checkbox('existingOnly', 'Existing notes only')}{checkbox('tags', 'Tags')}{checkbox('attachments', 'Attachments')}
        </details>
        <details open><summary className="cursor-pointer py-2 font-semibold">Groups</summary>
          {settings.groups.map((group, i) => <div key={i} className="mb-2 flex gap-1"><input aria-label={'Group query ' + (i + 1)} value={group.query} placeholder="Name or tag:topic" className="min-w-0 flex-1 rounded bg-neutral-800 p-1" onChange={e => patch({ groups: settings.groups.map((g, j) => j === i ? { ...g, query: e.target.value } : g) })} /><input aria-label={'Group color ' + (i + 1)} type="color" className="w-7" value={group.color} onChange={e => patch({ groups: settings.groups.map((g, j) => j === i ? { ...g, color: e.target.value } : g) })} /><button aria-label="Remove group" onClick={() => patch({ groups: settings.groups.filter((_, j) => i !== j) })}>×</button></div>)}
          <button className="py-2 text-violet-300" onClick={() => patch({ groups: [...settings.groups, { query: '', color: '#a78bfa' }] })}>Add group</button>
        </details>
        <details><summary className="cursor-pointer py-2 font-semibold">Display</summary>{checkbox('arrows', 'Arrows')}{slider('labels', 'Labels', 0, 2, 0.1)}{slider('nodeSize', 'Node size', 0.5, 3, 0.1)}{slider('linkWidth', 'Link thickness', 0.5, 5, 0.5)}</details>
        <details><summary className="cursor-pointer py-2 font-semibold">Forces</summary>{slider('repel', 'Repulsion', 20, 800, 10)}</details>
        <hr className="my-3 border-neutral-800" />
        <button className="w-full rounded bg-neutral-800 p-2 text-left" onClick={() => { const id = crypto.randomUUID(); setSaved(views => [...views, { id, name: 'Untitled graph', settings: structuredClone(settings) }]); setActive(id) }}>+ New graph</button>
        {saved.map((view, i) => <div key={view.id} className={'mt-2 rounded p-1 ' + (active === view.id ? 'ring-1 ring-violet-500' : '')}>
          <input aria-label={'Graph name ' + (i + 1)} className="w-full rounded bg-neutral-900 p-2" value={view.name} onChange={e => setSaved(views => views.map(v => v.id === view.id ? { ...v, name: e.target.value } : v))} onKeyDown={e => { if (e.key === 'Enter') e.currentTarget.blur() }} />
          <button className="px-2 py-1 text-violet-300" onClick={() => { setActive(view.id); setSettings(view.settings); setResetToken(n => n + 1) }}>Open saved view</button>
          <button aria-label={'Remove saved graph ' + view.name} className="float-right px-2 py-1" onClick={() => { setSaved(views => views.filter(v => v.id !== view.id)); if (active === view.id) setActive(null) }}>×</button>
        </div>)}
        </aside>}
      </div>
      <footer className="knowledge-status"><span>{graph.nodes.length} items · {graph.links.length} links</span></footer>
    </div>
    {menu && <div className="knowledge-context-menu" role="menu" aria-label={menu.note.title} style={{ left: menu.x, top: menu.y }}>
      <button role="menuitem" title="Copy the link to this note's graph on the web" onClick={() => { const { note } = menu; setMenu(null); void copySubgraphLink(note) }}><Link size={15} />Copy link</button>
    </div>}
  </div>
}
