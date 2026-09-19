// Open note tabs + back/forward history for the phone (the Expo app's
// lib/notesWorkspace.ts), on the shared workspace reducer and the same
// storage key desktop uses for its own copy.
import { closeNote, openNote, parseWorkspace, travelNote, type NotesWorkspace } from '@notes-engine/workspace'
import { readString, writeJson } from '@ui/lib/storage'

const KEY = 'twozero.notes.workspace'

class Workspace {
  state = $state<NotesWorkspace>(parseWorkspace(readString(KEY)))

  private set(next: NotesWorkspace): void {
    this.state = next
    writeJson(KEY, next)
  }

  visit = (id: string): void => this.set(openNote(this.state, id))
  /** Step back/forward; returns the note now active (or undefined at an end). */
  travel = (direction: 'back' | 'forward'): string | undefined => { this.set(travelNote(this.state, direction)); return this.state.active }
  /** Close a tab; returns the note that becomes active, if any. */
  close = (id: string): string | undefined => { this.set(closeNote(this.state, id)); return this.state.active }
}

export const workspace = new Workspace()
