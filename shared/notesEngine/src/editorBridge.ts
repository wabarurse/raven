import type { NoteDocument } from './knowledge'
import type { FileAsset } from './types'
import type { AttachmentTarget } from './attachments'
export type AttachmentRequest =
  | { type: 'attachment-load'; requestId: string; target: AttachmentTarget }
  | { type: 'attachment-share'; requestId: string; target: AttachmentTarget }
  | { type: 'attachment-copy'; requestId: string; text: string }
  | { type: 'note-export'; requestId: string; html: string }
export type AttachmentReply = { type: 'attachment-result'; requestId: string; base64?: string; mime?: string; name?: string; error?: string }
export type NoteMode = 'live' | 'source' | 'read'
export type NotePosition = { anchor: number; head: number; scrollTop: number }
export type EditorStateMessage = {
  type: 'state'; noteId: string; content: string; notes: NoteDocument[]; mode: NoteMode
  title?: string
  theme: 'dark' | 'light'; version: number; baseUrl?: string; position?: NotePosition; files?: FileAsset[]
}
export type EditorInbound = EditorStateMessage
  | AttachmentReply
  | { type: 'view-attachment'; target: AttachmentTarget }
  | { type: 'export-note' }
  | { type: 'blur' }
  | { type: 'insert'; text: string } | { type: 'command'; name: string } | { type: 'jump'; offset: number }
  | { type: 'created'; requestId: string; note?: NoteDocument; error?: string }
export type EditorOutbound =
  | AttachmentRequest | { type: 'close-attachment' }
  | { type: 'rename'; title: string }
  | { type: 'editing'; noteId: string; editing: boolean }
  | { type: 'quickSwitch' } | { type: 'entity'; entityType: string; id: string }
  | { type: 'ready' } | { type: 'error'; message: string }
  | { type: 'change'; noteId: string; content: string; version: number }
  | { type: 'navigate'; noteId: string; offset?: number }
  | { type: 'create'; requestId: string; title: string }
  | { type: 'position'; noteId: string; position: NotePosition }
  | { type: 'mode'; mode: NoteMode } | { type: 'external'; url: string }
