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
// WAB-231: app links (Claude, ChatGPT, Gemini, Notion, Slack, Linear, GitHub, Google Drive, Gmail, Outlook) — one registry.
export type { AppLink, AppLinkId, AppLinkMatch, AppLinkOptions, LinearIssue, LinearIssueRef, LinearIssueResolver } from './appLinks'
export { APP_LINKS, appLink, matchAppLink, formatAppLink, appLinkExtension, parseLinearIssueUrl, formatLinearIssueLink } from './appLinks'
// WAB-217 name kept for callers: the same paste handler.
export { linearLinkExtension } from './linearLinks'

// Local-first sync engine (plan 2026-07-10-local-first-notes-sync).
export type { SqlAdapter, SqlParam, BlobStore, SyncConfig } from './local/adapter'
export { configureSync, isConfigured } from './local/adapter'
export { originalRel, thumbnailRel } from './local/repo'
export { nextTitleSql, backfillTitlesSql } from './local/titles'
export { initSyncEngine, syncNow, kickPush, startAutoSync } from './sync/scheduler'
export { useSyncStatus, getSyncStatus } from './sync/status'
export { getSyncProgress, getLastSyncedAt, subscribeSyncStatus } from './sync/statusStore'
export type { SyncStatus } from './sync/status'
export type { SyncProgress } from './sync/statusStore'
export { countPending } from './sync/push'
export * from './knowledge'
// WAB-252: the explorer's date groups when sorted by a time.
export type { DateGroup } from './dateGroups'
export { dateBucket, groupByDate, plural } from './dateGroups'
export { useNoteDraft } from './useNoteDraft'
