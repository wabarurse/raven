import { useMemo, useRef } from 'react'
import { NotesEngine as SharedNotesEngine, type NotesEngineProps as SharedNotesEngineProps } from '@notes-engine/NotesEngine'
import { compareByDegree, entityDegrees } from '@graph'
import { useNotes, useCreateNote } from '../hooks/useNotes'
import { useLinks, useLinksForEntity, useCreateLink } from '../hooks/useLinks'
import { noteLabel } from './legacyWikiLinks'
import { useAppState } from '../lib/appState'
import { wikiLinkExtension } from './wikiLinkExtension'
import { noteSelectAll } from './noteSelectAll'

export type NotesEngineProps = SharedNotesEngineProps & { onNavigateToNote: (id: string) => void }

export function NotesEngine(props: NotesEngineProps) {
  const { openEntity } = useAppState()
  const { data: notes = [] } = useNotes()
  const { data: links = [] } = useLinks()
  const { data: existing = [] } = useLinksForEntity('note', props.noteId)
  const createLink = useCreateLink()
  const createNote = useCreateNote()
  const pending = useRef(new Set<string>())
  const degrees = entityDegrees(links)
  const targets = notes
    .filter((note) => note.id !== props.noteId)
    .map((note) => ({ type: 'note' as const, id: note.id, label: noteLabel(note.content) }))
    .sort((first, second) => compareByDegree(degrees, first, second))
  const current = useRef({ targets, existing, createLink, createNote, navigate: props.onNavigateToNote, openEntity })
  current.current = { targets, existing, createLink, createNote, navigate: props.onNavigateToNote, openEntity }
  const extensions = useMemo(() => [props.extensions ?? [], noteSelectAll, wikiLinkExtension({
    targets: () => current.current.targets,
    create: async (name) => {
      const note = await current.current.createNote.mutateAsync({ content: name })
      return { type: 'note', id: note.id, label: name }
    },
    open: (type, id) => {
      if (type === 'note') current.current.navigate(id)
      else current.current.openEntity(type, id)
    },
    pick: (target) => {
      const key = `${props.noteId}:${target.type}:${target.id}`
      const linked = current.current.existing.some((link) =>
        (link.entityAType === target.type && link.entityAId === target.id) ||
        (link.entityBType === target.type && link.entityBId === target.id))
      if (linked || pending.current.has(key)) return
      pending.current.add(key)
      current.current.createLink.mutate({
        entity_a_type: 'note', entity_a_id: props.noteId,
        entity_b_type: target.type, entity_b_id: target.id,
      }, { onSettled: () => pending.current.delete(key) })
    },
  })], [props.noteId, props.extensions])

  return <SharedNotesEngine {...props} extensions={extensions} />
}
