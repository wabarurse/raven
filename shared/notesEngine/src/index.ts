// Framework-free barrel of the notes engine: types, the local-first sync
// engine, the knowledge index and the small helpers every app shares. The
// CodeMirror extensions are imported by path (`@notes-engine/<module>`).
export type { Note, FileAsset, ApiError, EntityType, Link } from './types'
export { DEBOUNCE_MS, AUTOSAVE_MS } from './constants'
export { apiFetch, setApiToken, getApiToken, authHeaders, authHeadersFor, isApiTokenRejected, ApiTokenRejectedError } from './apiFetch'
export { stableFileUrl, stableThumbnailUrl, resolveFileUrl } from './fileUrls'
// WAB-192: Obsidian-style `![alt|WxH](src)` embed sizing.
export type { EmbedSize, ParsedEmbedAlt } from './embedSize'
export { parseEmbedAlt, formatEmbedAlt, withEmbedSize, resizeEmbedInMarkdown } from './embedSize'
export * from './attachments'
// WAB-231: app links (Notion, Slack, Linear, GitHub) — one registry.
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
export { getSyncStatus, getSyncError, syncErrorLabel, getSyncProgress, getLastSyncedAt, subscribeSyncStatus } from './sync/statusStore'
export type { SyncStatus, SyncErrorKind, SyncProgress } from './sync/statusStore'
export { countPending } from './sync/push'
export * from './knowledge'
// E2E encryption core (plan 2026-11-15-e2e-encryption, E1). Not wired into sync yet.
export * as e2e from './crypto'
// WAB-252: the explorer's date groups when sorted by a time.
export type { DateGroup } from './dateGroups'
export { dateBucket, groupByDate, plural } from './dateGroups'
