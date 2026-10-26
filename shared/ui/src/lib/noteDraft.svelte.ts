// One serialized local save queue per mounted note — port of the shared
// `useNoteDraft` hook. Typing debounces a save (AUTOSAVE_MS); navigation,
// blur and unmount flush it. A failed save keeps the text pending and shows
// a retry message instead of dropping the edit.

import { AUTOSAVE_MS } from '@notes-engine/constants'
import { updateNote } from './data.svelte'

export class NoteDraft {
  content = $state('')
  error = $state<string | null>(null)
  value: string
  private committed: string
  private pending: string | null = null
  private running: Promise<void> | null = null
  private timer: ReturnType<typeof setTimeout> | null = null
  private mounted = true

  constructor(readonly id: string, initialContent: string) {
    this.content = initialContent
    this.value = initialContent
    this.committed = initialContent
  }

  flush = (): Promise<void> => {
    if (this.timer) clearTimeout(this.timer)
    this.timer = null
    if (this.running) return this.running
    this.running = (async () => {
      while (this.pending !== null) {
        const next = this.pending
        this.pending = null
        try {
          await updateNote.run(this.id, { content: next })
          this.committed = next
          if (this.mounted) this.error = null
        } catch {
          if (this.pending === null) this.pending = next
          if (this.mounted) this.error = 'your changes could not be saved. retry before leaving.'
          break
        }
      }
    })().finally(() => { this.running = null })
    return this.running
  }

  change = (next: string): void => {
    this.value = next
    this.content = next
    this.pending = next
    if (this.timer) clearTimeout(this.timer)
    this.timer = setTimeout(() => { void this.flush() }, AUTOSAVE_MS)
  }

  /** A newer stored copy (sync, rename rewrite) replaces the text only when nothing local is unsaved. */
  receive(initialContent: string): void {
    if (this.pending === null && !this.running && initialContent !== this.committed) {
      this.committed = initialContent
      this.value = initialContent
      this.content = initialContent
    }
  }

  dispose(): void {
    this.mounted = false
    void this.flush()
  }
}
