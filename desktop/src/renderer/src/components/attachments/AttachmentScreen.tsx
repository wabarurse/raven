import { useEffect } from 'react'
import { useFiles, attachmentTarget } from '@notes-engine'
import { useAppState } from '../../lib/appState'
import { openAttachment } from './preview'

export function AttachmentScreen() {
  const { selectedByView, setActiveView } = useAppState(), { data: files = [], isLoading } = useFiles()
  const file = files.find(file => file.id === selectedByView.files)
  useEffect(() => { if (file) return openAttachment(attachmentTarget(file), () => setActiveView('notes')); return undefined }, [file?.id])
  return <div className="knowledge-empty"><p>{isLoading ? 'Opening attachment…' : file?.name ?? 'Attachment unavailable. Sync and retry.'}</p><button onClick={() => setActiveView('notes')}>Back to notes</button></div>
}
