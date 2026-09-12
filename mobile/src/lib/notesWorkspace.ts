import { useEffect, useSyncExternalStore } from 'react'
import Storage from 'expo-sqlite/kv-store'
import { emptyWorkspace, openNote, parseWorkspace, travelNote, closeNote, type NotesWorkspace } from '../../../shared/notesEngine/src/workspace'
let state = emptyWorkspace()
let loaded: Promise<void> | undefined
const listeners = new Set<() => void>()
let writes = Promise.resolve()
const emit = () => listeners.forEach(listener => listener())
function load() {
  return loaded ??= Storage.getItem('twozero.notes.workspace').then(value => { state = parseWorkspace(value); emit() }).catch(() => { /* Continue with the in-memory workspace. */ })
}
function set(next: NotesWorkspace) {
  state = next; emit()
  writes = writes.then(() => Storage.setItem('twozero.notes.workspace', JSON.stringify(next))).catch(() => {})
}
export function useNotesWorkspace() {
  useEffect(() => { void load() }, [])
  const workspace = useSyncExternalStore(listener => { listeners.add(listener); return () => { listeners.delete(listener) } }, () => state)
  return {
    workspace,
    visit: async (id: string) => { await load(); set(openNote(state, id)) },
    travel: (direction: 'back' | 'forward') => { const next = travelNote(state, direction); set(next); return next.active },
    close: (id: string) => { set(closeNote(state, id)); return state.active },
  }
}
