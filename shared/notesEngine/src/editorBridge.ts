import type { NoteDocument } from './knowledge'
export type NoteMode = 'live' | 'source' | 'read'
export type NotePosition = { anchor: number; head: number; scrollTop: number }
export type EditorStateMessage = {
  type: 'state'; noteId: string; content: string; notes: NoteDocument[]; mode: NoteMode
  title?: string
  theme: 'dark' | 'light'; version: number; baseUrl?: string; position?: NotePosition; media?: Record<string, string>
}
export type EditorInbound = EditorStateMessage
  | { type: 'blur' }
  | { type: 'insert'; text: string } | { type: 'command'; name: string } | { type: 'jump'; offset: number }
  | { type: 'created'; requestId: string; note?: NoteDocument; error?: string }
export type EditorOutbound =
  | { type: 'rename'; title: string }
  | { type: 'quickSwitch' } | { type: 'entity'; entityType: string; id: string }
  | { type: 'ready' } | { type: 'error'; message: string }
  | { type: 'change'; noteId: string; content: string; version: number }
  | { type: 'navigate'; noteId: string; offset?: number }
  | { type: 'create'; requestId: string; title: string }
  | { type: 'position'; noteId: string; position: NotePosition }
  | { type: 'mode'; mode: NoteMode } | { type: 'external'; url: string }
