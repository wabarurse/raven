import { useState } from 'react'
import { useFiles, useRenameFile, attachmentTarget } from '@notes-engine'
import type { FileAsset } from '@notes-engine/types'
import { useAppState } from '../../lib/appState'
import { shareAttachment } from './runtime'
import './attachments.css'

export function AttachmentCatalog({ query = '', onInsert }: { query?: string; onInsert?: (file: FileAsset) => void }) {
  const { data: files = [] } = useFiles(), rename = useRenameFile(), { openEntity } = useAppState()
  const [editing, setEditing] = useState<FileAsset | null>(null), [name, setName] = useState(''), [error, setError] = useState('')
  const visible = files.filter(file => (file.mimeType.startsWith('image/') || file.mimeType === 'application/pdf') && file.name.toLocaleLowerCase().includes(query.toLocaleLowerCase())).sort((a, b) => a.name.localeCompare(b.name))
  return <section className="attachment-catalog" aria-label="Attachments"><h3 className="attachment-section">Attachments</h3>
    {visible.map(file => <div className="attachment-file-row" key={file.id}>
      <button className="attachment-file-name" title={file.name + ' · ' + Math.ceil(file.sizeBytes / 1024) + ' KB'} aria-label={(onInsert ? 'Insert attachment ' : 'Open attachment ') + file.name} onClick={() => onInsert ? onInsert(file) : openEntity('file', file.id)}><span>{file.mimeType === 'application/pdf' ? '▤' : '▧'}</span><span>{file.name}</span></button>
      {!onInsert && <><button aria-label={'Rename ' + file.name} title="Rename attachment" onClick={() => { setName(file.name); setEditing(file); setError('') }}>✎</button><button aria-label={'Save ' + file.name} title="Save original" onClick={() => void shareAttachment(attachmentTarget(file)).catch(e => setError(e.message))}>↓</button></>}
    </div>)}
    {!visible.length && <p className="knowledge-empty-list">{query ? 'No matching attachments' : 'Photos and PDFs you import appear here.'}</p>}
    {editing && <div className="knowledge-dialog-backdrop"><form role="dialog" aria-label="Rename attachment" className="knowledge-dialog" onSubmit={async e => { e.preventDefault(); try { await rename.mutateAsync({ id: editing.id, name }); setEditing(null) } catch (e) { setError(e instanceof Error ? e.message : 'Could not rename attachment.') } }}><h2>Rename attachment</h2><input aria-label="Attachment name" autoFocus value={name} onChange={e => setName(e.target.value)} /><div className="knowledge-dialog-actions"><button type="button" onClick={() => setEditing(null)}>Cancel</button><button type="submit" disabled={rename.isPending}>Save</button></div>{error && <p role="alert">{error}</p>}</form></div>}
    {error && !editing && <p role="alert">{error}</p>}
  </section>
}
