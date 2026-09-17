import { useState } from 'react'
import { useFiles, useRenameFile, attachmentTarget } from '@notes-engine'
import type { FileAsset } from '@notes-engine/types'
import { ChevronDown, ChevronRight, Download, FileImage, FileText, Pencil } from 'lucide-react'
import { useAppState } from '../../lib/appState'
import { RowActions } from '../ui/row-actions'
import { shareAttachment } from './runtime'
import './attachments.css'

const COLLAPSED_KEY = 'twozero.attachments.collapsed'
/** The catalog only ever lists images and PDFs, so the icon is one of two marks. */
export const attachmentKind = (mimeType: string): 'image' | 'pdf' => (mimeType === 'application/pdf' ? 'pdf' : 'image')

export function AttachmentCatalog({ query = '', onInsert }: { query?: string; onInsert?: (file: FileAsset) => void }) {
  const { data: files = [] } = useFiles(), rename = useRenameFile(), { openEntity } = useAppState()
  const [editing, setEditing] = useState<FileAsset | null>(null), [name, setName] = useState(''), [error, setError] = useState('')
  // The reuse dialog IS the list, so it never collapses; in the sidebar it starts collapsed.
  const [collapsed, setCollapsed] = useState(() => !onInsert && localStorage.getItem(COLLAPSED_KEY) !== 'false')
  const visible = files.filter(file => (file.mimeType.startsWith('image/') || file.mimeType === 'application/pdf') && file.name.toLocaleLowerCase().includes(query.toLocaleLowerCase())).sort((a, b) => a.name.localeCompare(b.name))
  const toggle = () => setCollapsed(previous => { localStorage.setItem(COLLAPSED_KEY, String(!previous)); return !previous })
  return <section className="attachment-catalog" aria-label="Attachments" data-collapsed={collapsed ? 'true' : 'false'}>
    <h3 className="attachment-section">{onInsert ? 'Attachments' :
      <button className="attachment-section-toggle" aria-label="Attachments" aria-expanded={!collapsed} onClick={toggle}>
        {collapsed ? <ChevronRight size={13} /> : <ChevronDown size={13} />}<span>Attachments</span><small aria-hidden="true">{visible.length}</small>
      </button>}</h3>
    {!collapsed && <>
      {visible.map(file => {
        const kind = attachmentKind(file.mimeType), Icon = kind === 'pdf' ? FileText : FileImage
        return <div className="attachment-file-row" key={file.id} data-kind={kind}>
          <button className="attachment-file-name" title={file.name + ' · ' + Math.ceil(file.sizeBytes / 1024) + ' KB'} aria-label={(onInsert ? 'Insert attachment ' : 'Open attachment ') + file.name} onClick={() => onInsert ? onInsert(file) : openEntity('file', file.id)}><Icon size={15} className={'attachment-icon attachment-icon-' + kind} aria-hidden="true" /><span>{file.name}</span></button>
          {!onInsert && <RowActions name={file.name} actions={[
            { label: 'Rename', icon: <Pencil size={14} />, onSelect: () => { setName(file.name); setEditing(file); setError('') } },
            { label: 'Save original', icon: <Download size={14} />, onSelect: () => void shareAttachment(attachmentTarget(file)).catch(e => setError(e.message)) },
          ]} />}
        </div>
      })}
      {!visible.length && <p className="knowledge-empty-list">{query ? 'No matching attachments' : 'Photos and PDFs you import appear here.'}</p>}
    </>}
    {editing && <div className="knowledge-dialog-backdrop"><form role="dialog" aria-label="Rename attachment" className="knowledge-dialog" onSubmit={async e => { e.preventDefault(); try { await rename.mutateAsync({ id: editing.id, name }); setEditing(null) } catch (e) { setError(e instanceof Error ? e.message : 'Could not rename attachment.') } }}><h2>Rename attachment</h2><input aria-label="Attachment name" autoFocus value={name} onChange={e => setName(e.target.value)} /><div className="knowledge-dialog-actions"><button type="button" onClick={() => setEditing(null)}>Cancel</button><button type="submit" disabled={rename.isPending}>Save</button></div>{error && <p role="alert">{error}</p>}</form></div>}
    {error && !editing && <p role="alert">{error}</p>}
  </section>
}
