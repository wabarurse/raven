import { AttachmentCatalog } from '../../components/attachments/AttachmentCatalog'
import { useMemo, useState } from 'react'
import { buildNoteIndex, groupByDate, plural, searchNotes } from '@notes-engine'
import { ArrowDownAZ, ArrowLeft, Bookmark, ChevronDown, ChevronRight, ChevronsUpDown, FilePlus2, Files, FolderPlus, PanelLeftClose, RotateCcw, Search, Trash2 } from 'lucide-react'
import { useNotes, useCreateNote, useUpdateNote, useDeleteNote, useTrashedNotes, useRestoreNote, useHardDeleteNote } from '../../hooks/useNotes'
import { DropdownMenu, DropdownMenuTrigger, DropdownMenuContent, DropdownMenuItem } from '../../components/ui/dropdown-menu'
import { RowActions } from '../../components/ui/row-actions'
import type { Note } from '../../lib/api/types'
import { SyncStatusPill } from '../../components/SyncStatusPill'
import { PaneResizeHandle } from '../../components/notes/PaneResizeHandle'

type Props = { selectedNoteId?: string; onSelect: (id: string, offset?: number) => void; onCollapse?: () => void }
export function NotesList({ selectedNoteId, onSelect, onCollapse }: Props) {
  const [section, setSection] = useState<'files' | 'search' | 'bookmarks' | 'trash'>('files')
  const [query, setQuery] = useState('')
  // Modified (new to old) by default: editing a note moves it to the top (WAB-252).
  const [sort, setSort] = useState(() => localStorage.getItem('twozero.notes.sort') ?? 'updated')
  const [width, setWidth] = useState(() => Math.max(220, Math.min(480, Number(localStorage.getItem('twozero.notes.filesWidth')) || 280)))
  const [collapsed, setCollapsed] = useState<Set<string>>(new Set())
  const [moving, setMoving] = useState<Note | 'new-folder' | null>(null)
  const [destination, setDestination] = useState('')
  const [error, setError] = useState('')
  const { data: notes = [] } = useNotes(), { data: trashed = [] } = useTrashedNotes()
  const create = useCreateNote(), update = useUpdateNote(), remove = useDeleteNote(), restore = useRestoreNote(), hardDelete = useHardDeleteNote()
  const index = useMemo(() => buildNoteIndex(section === 'trash' ? trashed : notes), [notes, trashed, section])
  const matches = searchNotes(index, section === 'search' ? query : '')
  const visible = matches.filter(r => section !== 'bookmarks' || notes.find(n => n.id === r.note.id)?.isBookmarked).sort((a, b) => {
    if (section === 'search' && query) return b.score - a.score
    const first = (section === 'trash' ? trashed : notes).find(n => n.id === a.note.id)!, second = (section === 'trash' ? trashed : notes).find(n => n.id === b.note.id)!
    return Number(second.isBookmarked) - Number(first.isBookmarked) || (sort === 'title' ? first.title.localeCompare(second.title) : (sort === 'updated' ? second.updatedAt.localeCompare(first.updatedAt) : second.createdAt.localeCompare(first.createdAt)))
  })
  const createNote = () => create.mutate({}, { onSuccess: note => onSelect(note.id), onError: () => setError('Could not create note.') })
  // WAB-252: sorted by a time, the tree folds under date groups (today, yesterday, this week, …).
  const grouped = section === 'files' && sort !== 'title'
  const groups = grouped ? groupByDate(visible, r => { const note = notes.find(n => n.id === r.note.id)!; return sort === 'created' ? note.createdAt : note.updatedAt }) : []
  const toggle = (path: string) => setCollapsed(previous => { const next = new Set(previous); next.has(path) ? next.delete(path) : next.add(path); return next })
  const row = (result: typeof visible[number], depth = 0) => {
    const note = (section === 'trash' ? trashed : notes).find(n => n.id === result.note.id)!
    return <div key={note.id} className={'knowledge-file-row ' + (selectedNoteId === note.id ? 'is-selected' : '')} style={{ paddingLeft: 12 + depth * 14 }}>
      <button className="knowledge-file-name" title={note.title} onClick={() => section !== 'trash' && onSelect(note.id, section === 'search' ? result.offset : undefined)}>
        {note.isBookmarked && <Bookmark size={11} fill="currentColor" />}<span>{section === 'search' ? note.title : note.title.split('/').at(-1)}</span>
        {section === 'search' && query && <small>{result.excerpt}</small>}
      </button>
      {section === 'trash' ? <><button aria-label={'Restore ' + note.title} className="knowledge-icon" onClick={() => restore.mutate(note.id)}><RotateCcw size={14} /></button><button aria-label={'Delete forever ' + note.title} className="knowledge-icon" onClick={() => hardDelete.mutate(note.id)}><Trash2 size={14} /></button></> :
        <RowActions name={note.title} actions={[
          { label: note.isBookmarked ? 'Remove bookmark' : 'Bookmark', icon: <Bookmark size={14} />, onSelect: () => update.mutate({ id: note.id, body: { is_bookmarked: !note.isBookmarked } }) },
          { label: 'Move to folder…', onSelect: () => { setMoving(note); setDestination(note.title.includes('/') ? note.title.slice(0, note.title.lastIndexOf('/')) : '') } },
          { label: 'Move to trash', icon: <Trash2 size={14} />, variant: 'destructive', separatorBefore: true, onSelect: () => { if (note.id === selectedNoteId) onSelect(''); remove.mutate(note.id) } },
        ]} />}
    </div>
  }
  const tree = (items: typeof visible, prefix = '', depth = 0): React.ReactNode => {
    const children = items.filter(r => r.note.title.startsWith(prefix))
    const folders = [...new Set(children.flatMap(r => { const tail = r.note.title.slice(prefix.length); return tail.includes('/') ? [tail.split('/')[0]] : [] }))].sort()
    return <>{folders.map(folder => { const path = prefix + folder + '/'; return <div key={path}>
      <button className="knowledge-folder" style={{ paddingLeft: 7 + depth * 14 }} aria-expanded={!collapsed.has(path)} onClick={() => toggle(path)}>{collapsed.has(path) ? <ChevronRight size={13} /> : <ChevronDown size={13} />}{folder}</button>
      {!collapsed.has(path) && tree(items, path, depth + 1)}
    </div> })}{children.filter(r => !r.note.title.slice(prefix.length).includes('/')).map(r => row(r, depth))}</>
  }
  const dateGroups = () => groups.map(group => { const key = 'date:' + group.key; return <section key={group.key} className="knowledge-date-group" aria-label={group.label}>
    <button className="knowledge-date-fold" aria-expanded={!collapsed.has(key)} onClick={() => toggle(key)}><ChevronRight size={12} aria-hidden="true" /><span>{group.label}</span><span className="knowledge-date-count">{plural(group.items.length, 'note')}</span></button>
    {!collapsed.has(key) && tree(group.items)}
  </section> })
  return <aside className="knowledge-files" aria-label="Note files" style={{ width }}>
    <PaneResizeHandle label="Resize file explorer" value={width} onChange={next => { setWidth(next); localStorage.setItem('twozero.notes.filesWidth', String(next)) }} />
    <div className="knowledge-file-tabs">
      {([['files', Files, 'Files'], ['search', Search, 'Search notes'], ['bookmarks', Bookmark, 'Bookmarks']] as const).map(([id, Icon, label]) => <button key={id} className="knowledge-icon" aria-label={label} title={label} aria-pressed={section === id} onClick={() => setSection(id)}><Icon size={17} /></button>)}
      {onCollapse && <button className="knowledge-icon knowledge-collapse" aria-label="Collapse file explorer" title="Collapse file explorer" onClick={onCollapse}><PanelLeftClose size={17} /></button>}
    </div>
    <div className="knowledge-file-actions">
      {section === 'trash' ? <button className="knowledge-icon" aria-label="Back to files" onClick={() => setSection('files')}><ArrowLeft size={16} /></button> : <>
        <button className="knowledge-icon" aria-label="+ New" title="New note" disabled={create.isPending} onClick={createNote}><FilePlus2 size={17} /></button>
        <button className="knowledge-icon" aria-label="New folder" title="New folder" onClick={() => { setMoving('new-folder'); setDestination('') }}><FolderPlus size={17} /></button>
      </>}
      <DropdownMenu><DropdownMenuTrigger className="knowledge-icon" aria-label="Change sort order" title="Change sort order"><ArrowDownAZ size={17} /></DropdownMenuTrigger><DropdownMenuContent>
        {([['title', 'File name (A to Z)'], ['updated', 'Modified time (new to old)'], ['created', 'Created time (new to old)']] as const).map(([value, label]) => <DropdownMenuItem key={value} onSelect={() => { setSort(value); localStorage.setItem('twozero.notes.sort', value) }}>{sort === value ? '✓ ' : ''}{label}</DropdownMenuItem>)}
      </DropdownMenuContent></DropdownMenu>
      <button className="knowledge-icon" title="Collapse all folders" aria-label="Collapse all folders" onClick={() => setCollapsed(new Set(visible.flatMap(r => { const parts = r.note.title.split('/'); return parts.slice(0, -1).map((_, i) => parts.slice(0, i + 1).join('/') + '/') })))}><ChevronsUpDown size={16} /></button>
    </div>
    {section === 'search' && <div className="knowledge-search"><Search size={15} /><input autoFocus aria-label="Search notes" placeholder="Search..." value={query} onChange={e => setQuery(e.target.value)} /></div>}
    {(section === 'bookmarks' || section === 'trash') && <div className="knowledge-section-label">{section === 'trash' ? 'Trash' : 'Bookmarks'}</div>}
    <div className="knowledge-file-scroll">{grouped ? dateGroups() : section === 'files' ? tree(visible) : visible.map(r => row(r))}{!visible.length && <p className="knowledge-empty-list">{section === 'search' ? 'No matching notes' : section === 'bookmarks' ? 'Bookmark a note to see it here.' : section === 'trash' ? 'Trash is empty' : 'No notes yet'}</p>}{(section === 'files' || section === 'search') && <AttachmentCatalog query={section === 'search' ? query : ''} />}</div>
    <div className="knowledge-vault"><span>TwoZero</span><SyncStatusPill compact /><button className="knowledge-icon" title={'Trash (' + trashed.length + ')'} aria-label="Trash" onClick={() => setSection('trash')}><Trash2 size={15} /></button></div>
    {error && <p role="alert">{error}</p>}
    {moving && <div className="knowledge-dialog-backdrop" onMouseDown={() => setMoving(null)}><div role="dialog" aria-label={moving === 'new-folder' ? 'New folder' : 'Move note'} className="knowledge-dialog" onMouseDown={e => e.stopPropagation()}>
      <h2>{moving === 'new-folder' ? 'Create a note in a new folder' : 'Move note'}</h2><input autoFocus aria-label="Destination folder" placeholder="Projects/Ideas" value={destination} onChange={e => setDestination(e.target.value)} />
      <div className="knowledge-dialog-actions"><button onClick={() => setMoving(null)}>Cancel</button><button onClick={async () => { try { const folder = destination.trim().replace(/^\/+|\/+$/g, ''); if (moving === 'new-folder') { if (!folder) return; const note = await create.mutateAsync({ title: folder + '/Untitled' }); onSelect(note.id) } else await update.mutateAsync({ id: moving.id, body: { title: (folder ? folder + '/' : '') + moving.title.split('/').at(-1) } }); setMoving(null) } catch { setError('Could not save the folder. Please retry.') } }}>{moving === 'new-folder' ? 'Create' : 'Move'}</button></div>
    </div></div>}
  </aside>
}
