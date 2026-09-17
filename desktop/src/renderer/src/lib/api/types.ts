// Shared types come from the notes engine; platform-specific types are defined here.
export type { Note, FileAsset, ApiError, EntityType, Link } from '@notes-engine'

export type Hnote = {
  id: string
  title: string | null
  previewUrl: string | null
  isPinned: boolean
  createdAt: string
  updatedAt: string
}

export type Connection = {
  id: string
  application: string
  scopes: string[]
  displayName: string | null
  tokenExpiresAt: string | null
  /** WAB-217: Linear workspace URL key; null for other applications. */
  workspace: string | null
  createdAt: string
  updatedAt: string
}
