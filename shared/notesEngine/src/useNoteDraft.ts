import { useCallback, useEffect, useRef, useState } from 'react'
import { useUpdateNote } from './hooks/useNotes'
import { AUTOSAVE_MS } from './constants'

/** One serialized local save queue per mounted note. Flush before navigation/background. */
export function useNoteDraft(id: string, initialContent: string) {
  const update = useUpdateNote()
  const save = useRef(update.mutateAsync)
  save.current = update.mutateAsync
  const [content, setContent] = useState(initialContent)
  const [error, setError] = useState<string | null>(null)
  const value = useRef(initialContent)
  const committed = useRef(initialContent)
  const pending = useRef<string | null>(null)
  const running = useRef<Promise<void> | null>(null)
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null)
  const mounted = useRef(true)
  const flush = useCallback((): Promise<void> => {
    if (timer.current) clearTimeout(timer.current)
    timer.current = null
    if (running.current) return running.current
    running.current = (async () => {
      while (pending.current !== null) {
        const next = pending.current
        pending.current = null
        try {
          await save.current({ id, body: { content: next } })
          committed.current = next
          if (mounted.current) setError(null)
        } catch {
          if (pending.current === null) pending.current = next
          if (mounted.current) setError('Your changes could not be saved. Retry before leaving.')
          break
        }
      }
    })().finally(() => { running.current = null })
    return running.current
  }, [id])
  const change = useCallback((next: string) => {
    value.current = next
    setContent(next)
    pending.current = next
    if (timer.current) clearTimeout(timer.current)
    timer.current = setTimeout(() => { void flush() }, AUTOSAVE_MS)
  }, [flush])
  useEffect(() => {
    if (pending.current === null && !running.current && initialContent !== committed.current) {
      committed.current = initialContent
      value.current = initialContent
      setContent(initialContent)
    }
  }, [initialContent])
  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false; void flush() }
  }, [flush])
  return { content, change, flush, error, value }
}
