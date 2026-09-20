// Export a note as PDF: v1's `prepareNoteHtml` builds the print-ready document
// (math, tables, embeds, attachment images and PDF pages inlined); the native
// side renders it and asks where to save. Messages mirror v1's toasts.
import { prepareNoteHtml } from '@v1/lib/exportNotePdf'
import type { Note } from '@notes-engine/types'
import type { NoteDocument } from '@notes-engine/knowledge'
import { platform } from './platform'
import { toast } from './toast.svelte'

/** Same rule as v1 (lib/exportNotePdf.ts). */
export function sanitizeFileName(name: string): string {
  return name.replace(/[/\\?%*:|"<>]/g, '').replace(/\s+/g, ' ').trim().slice(0, 80) || 'note'
}

export async function exportNotePdf(note: Note, notes: readonly NoteDocument[] = []): Promise<void> {
  try {
    const html = await prepareNoteHtml(note, notes)
    const result = await platform().pdf.exportNote(html, `${sanitizeFileName(note.title)}.pdf`)
    if (result.ok) toast.success('Note exported as PDF')
    else if (!result.canceled) toast.error(result.error ?? 'Failed to export PDF')
  } catch (err) {
    toast.error(err instanceof Error ? err.message : 'Failed to export PDF')
  }
}
