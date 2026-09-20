// Wire shapes for GET /api/sync/pull and POST /api/sync/push. Must stay in
// step with backend/internal/sync/types.go.

export type SyncNoteWire = {
  baseUpdatedAt?: string | null
  id: string
  title: string
  content: string
  isPinned: boolean
  /** WAB-45 — the note's web page is served only while this is true. */
  isPublic: boolean
  isDeleted: boolean
  createdAt: string
  updatedAt: string
}

export type SyncFilePullWire = {
  id: string
  name: string
  mimeType: string
  sizeBytes: number
  url: string
  thumbnailUrl: string | null
  isPinned: boolean
  isDeleted: boolean
  createdAt: string
  updatedAt: string
}

export type SyncFilePushWire = {
  id: string
  name: string
  ext: string
  mimeType: string
  sizeBytes: number
  hasThumbnail: boolean
  isPinned: boolean
  isDeleted: boolean
  createdAt: string
  updatedAt: string
}

export type PullResponse = {
  cursor?: string
  serverTime: string
  notes: SyncNoteWire[]
  files: SyncFilePullWire[]
}

export type PushRequest = {
  clientTime: string
  notes: SyncNoteWire[]
  files: SyncFilePushWire[]
}

export type PushResponse = {
  serverTime: string
  applied: { notes: number; files: number }
  notes?: SyncNoteWire[]
}
