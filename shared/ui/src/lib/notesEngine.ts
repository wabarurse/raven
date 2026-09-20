// Framework-free face of `shared/notesEngine` for the Svelte app. The package
// barrel (index.ts) also exports React hooks and a React context; `@notes-engine`
// resolves here instead (vite.config.ts + tsconfig paths) so importing the
// engine — directly or through a reused v1 module — never pulls React in.
export type { Note, FileAsset, ApiError, EntityType, Link } from '@notes-engine/types'
export { DEBOUNCE_MS, AUTOSAVE_MS } from '@notes-engine/constants'
export { apiFetch } from '@notes-engine/apiFetch'
export { stableFileUrl, stableThumbnailUrl, resolveFileUrl } from '@notes-engine/fileUrls'
export type { EmbedSize, ParsedEmbedAlt } from '@notes-engine/embedSize'
export { parseEmbedAlt, formatEmbedAlt, withEmbedSize, resizeEmbedInMarkdown } from '@notes-engine/embedSize'
export * from '@notes-engine/attachments'
export type { AppLink, AppLinkId, AppLinkMatch, AppLinkOptions, LinearIssue, LinearIssueRef, LinearIssueResolver } from '@notes-engine/appLinks'
export { APP_LINKS, appLink, matchAppLink, formatAppLink, appLinkExtension, parseLinearIssueUrl, formatLinearIssueLink } from '@notes-engine/appLinks'
export { linearLinkExtension } from '@notes-engine/linearLinks'
export type { SqlAdapter, SqlParam, BlobStore, SyncConfig } from '@notes-engine/local/adapter'
export { configureSync, isConfigured } from '@notes-engine/local/adapter'
export { originalRel, thumbnailRel } from '@notes-engine/local/repo'
export { nextTitleSql, backfillTitlesSql } from '@notes-engine/local/titles'
export { initSyncEngine, syncNow, kickPush, startAutoSync } from '@notes-engine/sync/scheduler'
export { getSyncStatus, getSyncProgress, getLastSyncedAt, subscribeSyncStatus } from '@notes-engine/sync/statusStore'
export type { SyncStatus, SyncProgress } from '@notes-engine/sync/statusStore'
export { countPending } from '@notes-engine/sync/push'
export * from '@notes-engine/knowledge'
