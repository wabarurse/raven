import { useEffect, useRef, useState } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { noteKeys, useNotes, useUpdateNote } from './useNotes'
import { useLinks } from './useLinks'
import { legacyWikiLinkUpdates } from '../components/legacyWikiLinks'

/** Backfill each loaded note before editing, including notes hydrated later by sync. */
export function useLegacyWikiLinks() {
  const notes = useNotes()
  const links = useLinks()
  const { mutateAsync: updateNote } = useUpdateNote()
  const qc = useQueryClient()
  const processed = useRef(new Set<string>())
  const busy = useRef(false)
  const [status, setStatus] = useState<'loading' | 'ready' | 'error'>('loading')
  const unseen = notes.data?.filter(note => !processed.current.has(note.id)) ?? []
  const updates = notes.isSuccess && links.isSuccess
    ? legacyWikiLinkUpdates(notes.data, links.data).filter(note => !processed.current.has(note.id))
    : []
  useEffect(() => {
    if (busy.current || status === 'error' || !notes.isSuccess || !links.isSuccess) return
    // Only visit each note once per screen session. Later typing/deleting references
    // must not trigger a backfill against an editor's still-debounced content.
    busy.current = true
    void (async () => {
      try {
        for (const { id, content } of updates) await updateNote({ id, body: { content } })
        if (updates.length) await qc.invalidateQueries({ queryKey: noteKeys.all })
        unseen.forEach(note => processed.current.add(note.id))
        setStatus('ready')
      } catch {
        setStatus('error')
      } finally {
        busy.current = false
      }
    })()
  }, [notes.data, notes.isSuccess, links.data, links.isSuccess, updateNote, qc, status])
  return {
    status: status === 'error' ? status : updates.length ? 'loading' : status,
    retry: () => setStatus('loading'),
  }
}
