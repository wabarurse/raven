import { useCallback, useEffect, useRef } from 'react'
import { Crepe } from '@milkdown/crepe'
import { Milkdown, MilkdownProvider, useEditor } from '@milkdown/react'
import { listener, listenerCtx } from '@milkdown/kit/plugin/listener'
import '@milkdown/crepe/theme/common/style.css'
import '@milkdown/crepe/theme/frame.css'
import { useUpdateNote } from '../hooks/useNotes'

type Props = {
  noteId: string
  initialContent: string
}

const DEBOUNCE_MS = 600

function EditorInner({ noteId, initialContent }: Props) {
  const { mutate: updateNote } = useUpdateNote()

  // Use refs for values that must be stable across renders but shouldn't trigger
  // re-renders themselves (rerender-use-ref-transient-values).
  const activeNoteIdRef = useRef(noteId)
  const pendingTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const pendingContentRef = useRef<string | null>(null)

  // Flush any queued save immediately — safe to call multiple times.
  const flushSave = useCallback(() => {
    if (pendingTimerRef.current !== null) {
      clearTimeout(pendingTimerRef.current)
      pendingTimerRef.current = null
    }
    if (pendingContentRef.current !== null) {
      updateNote({ id: activeNoteIdRef.current, body: { content: pendingContentRef.current } })
      pendingContentRef.current = null
    }
  }, [updateNote])

  // When the note id changes: flush the previous note's save, then update the ref.
  useEffect(() => {
    if (activeNoteIdRef.current !== noteId) {
      flushSave()
      activeNoteIdRef.current = noteId
    }
  }, [noteId, flushSave])

  // Flush on unmount so the last keystroke is never lost.
  useEffect(() => {
    return () => flushSave()
  }, [flushSave])

  const scheduleUpdate = useCallback(
    (content: string) => {
      pendingContentRef.current = content
      if (pendingTimerRef.current !== null) clearTimeout(pendingTimerRef.current)
      pendingTimerRef.current = setTimeout(() => {
        pendingTimerRef.current = null
        if (pendingContentRef.current !== null) {
          updateNote({
            id: activeNoteIdRef.current,
            body: { content: pendingContentRef.current },
          })
          pendingContentRef.current = null
        }
      }, DEBOUNCE_MS)
    },
    [updateNote],
  )

  useEditor((root) => {
    const crepe = new Crepe({
      root,
      defaultValue: initialContent,
      features: {
        [Crepe.Feature.Toolbar]: true,
        [Crepe.Feature.ImageBlock]: false,
      },
    })

    crepe.editor.use(listener).config((ctx) => {
      ctx.get(listenerCtx).markdownUpdated((_, markdown) => {
        scheduleUpdate(markdown)
      })
    })

    return crepe
  })

  return <Milkdown />
}

// Re-key on noteId so Milkdown fully remounts per note — avoids stale content
// and ensures the flush effect fires correctly on note switch.
export function NoteEditor({ noteId, initialContent }: Props) {
  return (
    <MilkdownProvider>
      <EditorInner key={noteId} noteId={noteId} initialContent={initialContent} />
    </MilkdownProvider>
  )
}
