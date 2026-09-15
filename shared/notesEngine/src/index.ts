export type { Note, FileAsset, ApiError, EntityType, Link } from './types'
export { DEBOUNCE_MS, AUTOSAVE_MS } from './constants'
export { NotesEngineProvider, useEngineBaseUrl } from './context'
export { apiFetch } from './apiFetch'
export { stableFileUrl, stableThumbnailUrl, resolveFileUrl } from './fileUrls'
// WAB-192: Obsidian-style `![alt|WxH](src)` embed sizing.
export type { EmbedSize, ParsedEmbedAlt } from './embedSize'
export { parseEmbedAlt, formatEmbedAlt, withEmbedSize, resizeEmbedInMarkdown } from './embedSize'
export {
  noteKeys,
  useNotes,
  useNote,
  useCreateNote,
  useUpdateNote,
  useDeleteNote,
  useTrashedNotes,
  useRestoreNote,
  useHardDeleteNote,
} from './hooks/useNotes'
export { fileKeys, useFiles, useUploadFile, useDeleteFile, useRenameFile } from './hooks/useFiles'
export * from './attachments'
// WAB-217: Linear issue links.
export type { LinearIssue, LinearIssueRef, LinearIssueResolver } from './linearLinks'
export { parseLinearIssueUrl, formatLinearIssueLink, linearLinkExtension } from './linearLinks'

// Local-first sync engine (plan 2026-07-10-local-first-notes-sync).
export type { SqlAdapter, SqlParam, BlobStore, SyncConfig } from './local/adapter'
export { configureSync, isConfigured } from './local/adapter'
export { originalRel, thumbnailRel } from './local/repo'
export { nextTitleSql, backfillTitlesSql } from './local/titles'
export { initSyncEngine, syncNow, kickPush, startAutoSync } from './sync/scheduler'
export { useSyncStatus, getSyncStatus } from './sync/status'
export type { SyncStatus } from './sync/status'
export { countPending } from './sync/push'
export * from './knowledge'
export { useNoteDraft } from './useNoteDraft'
