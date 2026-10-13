// Every read and write the screens make — the Svelte counterpart of v1's
// hooks (desktop/src/renderer/src/hooks, shared/*/hooks). Notes and files are
// local-first: they go through the shared engine's repo (SQLite) and a kicked
// background push, never the HTTP API. Links, handwritten notes and
// connections are server data read through the API.

import * as repo from '@notes-engine/local/repo'
import { apiFetch } from '@notes-engine/apiFetch'
import { getReadUriBytes } from '@notes-engine/local/adapter'
import { kickPush } from '@notes-engine/sync/scheduler'
import type { EntityType, FileAsset, Link, Note } from '@notes-engine/types'
import { createQuery, Mutation, queryCache } from './query.svelte'
import { apiBaseUrl } from './config'

// ── notes (local-first) ────────────────────────────────────────────────────

export const noteKeys = { all: ['notes'] as const, trash: ['notes', 'trash'] as const }
export const fileKeys = { all: ['files'] as const }

export type NoteBody = { title?: string | null; content?: string; is_bookmarked?: boolean; is_public?: boolean }

export const useNotes = () => createQuery<Note[]>(() => ({ key: noteKeys.all, fn: () => repo.listNotes() }))
export const useTrashedNotes = () => createQuery<Note[]>(() => ({ key: noteKeys.trash, fn: () => repo.listTrashedNotes() }))

const notesChanged = (push = true) => {
  void queryCache.invalidate(noteKeys.all)
  if (push) kickPush()
}

export const createNote = new Mutation(async (body: NoteBody = {}) => {
  const note = await repo.createNote(body)
  notesChanged()
  return note
})
export const updateNote = new Mutation(async (id: string, body: NoteBody) => {
  const note = await repo.updateNote(id, body)
  notesChanged()
  return note
})
export const deleteNote = new Mutation(async (id: string) => { await repo.deleteNote(id); notesChanged() })
export const restoreNote = new Mutation(async (id: string) => { await repo.restoreNote(id); notesChanged() })
/** Permanently delete a note from the local mirror (no restore afterwards). */
export const hardDeleteNote = new Mutation(async (id: string) => { await repo.hardDeleteNote(id); notesChanged(false) })

// ── files / attachments (local-first) ─────────────────────────────────────

export const useFiles = () => createQuery<FileAsset[]>(() => ({ key: fileKeys.all, fn: () => repo.listFiles() }))

type UploadInput = File | { uri: string; name: string; type?: string }

export function inferredMime(name: string, mime?: string): string {
  if (mime) return mime
  const types: Record<string, string> = { pdf: 'application/pdf', png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp', svg: 'image/svg+xml', avif: 'image/avif' }
  return types[name.split('.').at(-1)?.toLocaleLowerCase() ?? ''] ?? 'application/octet-stream'
}

async function toBytes(input: UploadInput): Promise<{ name: string; mime: string; bytes: Uint8Array }> {
  if (typeof (input as File).arrayBuffer === 'function' && !(input as { uri?: string }).uri) {
    const file = input as File
    return { name: file.name, mime: inferredMime(file.name, file.type), bytes: new Uint8Array(await file.arrayBuffer()) }
  }
  const picked = input as { uri: string; name: string; type?: string }
  const read = getReadUriBytes()
  if (!read) throw new Error('readUriBytes not configured for this platform')
  return { name: picked.name, mime: inferredMime(picked.name, picked.type), bytes: await read(picked.uri) }
}

const filesChanged = () => {
  void queryCache.invalidate(fileKeys.all)
  kickPush()
}

export const uploadFile = new Mutation(async (input: UploadInput): Promise<FileAsset> => {
  const { name, mime, bytes } = await toBytes(input)
  const file = await repo.createFileFromBytes(name, mime, bytes)
  filesChanged()
  return file
})
export const renameFile = new Mutation(async (id: string, name: string) => { const file = await repo.renameFile(id, name); filesChanged(); return file }, { toastErrors: false })
export const deleteFile = new Mutation(async (id: string) => { await repo.deleteFile(id); filesChanged() })

// ── links (server) ─────────────────────────────────────────────────────────

export const linkKeys = {
  all: ['links'] as const,
  forEntity: (type: EntityType, id: string) => ['links', type, id] as const,
}

export const useLinks = (enabled: () => boolean = () => true) =>
  createQuery<Link[]>(() => ({ key: linkKeys.all, enabled: enabled(), fn: () => apiFetch<Link[]>(apiBaseUrl(), '/api/links') }))

export const useLinksForEntity = (entity: () => { type: EntityType; id: string }) =>
  createQuery<Link[]>(() => {
    const { type, id } = entity()
    return { key: linkKeys.forEntity(type, id), enabled: !!type && !!id, fn: () => apiFetch<Link[]>(apiBaseUrl(), `/api/links?entity_type=${type}&entity_id=${id}`) }
  })

export type LinkBody = { entity_a_type: EntityType; entity_a_id: string; entity_b_type: EntityType; entity_b_id: string }

export const createLink = new Mutation(async (body: LinkBody) => {
  const link = await apiFetch<Link>(apiBaseUrl(), '/api/links', { method: 'POST', body: JSON.stringify(body) })
  void queryCache.invalidate(linkKeys.all)
  return link
})
export const deleteLink = new Mutation(async (id: string) => {
  await apiFetch<{ id: string }>(apiBaseUrl(), `/api/links/${id}`, { method: 'DELETE' })
  void queryCache.invalidate(linkKeys.all)
})

// ── handwritten notes (server mirror of the iPad's pushes; view-only) ──────

export type Hnote = { id: string; title: string | null; previewUrl: string | null; isPinned: boolean; createdAt: string; updatedAt: string }
export type HnotePage = { id: string; hnoteId: string; position: number; previewUrl: string | null; drawingUrl: string | null; backgroundUrl: string | null; template: string; createdAt: string; updatedAt: string }

export const hnoteKeys = {
  all: ['hnotes'] as const,
  detail: (id: string) => ['hnotes', 'detail', id] as const,
  pages: (id: string) => ['hnotes', 'pages', id] as const,
}

/** Where the handwritten-notes list comes from: the server (desktop, view-only) or the device (mobile, the writer). */
export type HnoteSource = { list: () => Promise<Hnote[]>; staleTime: number; refetchOnFocus: boolean }

// Short stale time + refetch-on-focus so an iPad sync shows up when you come
// back to the window; previewUrl carries a ?v=updatedAt buster.
let hnoteSource: HnoteSource = { list: () => apiFetch<Hnote[]>(apiBaseUrl(), '/api/hnotes'), staleTime: 30_000, refetchOnFocus: true }

/** Mobile keeps handwritten notes on the device (local-first); it swaps the list source once at startup. */
export function configureHnoteSource(source: HnoteSource): void {
  hnoteSource = source
}

export const useHnotes = (enabled: () => boolean = () => true) =>
  createQuery<Hnote[]>(() => ({ key: hnoteKeys.all, enabled: enabled(), staleTime: hnoteSource.staleTime, refetchOnFocus: hnoteSource.refetchOnFocus, fn: () => hnoteSource.list() }))

/** Library metadata is editable on desktop; ink remains owned by the iPad. */
export const bookmarkHnote = new Mutation(async (id: string, bookmarked: boolean) => {
  await apiFetch<Hnote>(apiBaseUrl(), `/api/hnotes/${id}`, { method: 'PATCH', body: JSON.stringify({ is_pinned: bookmarked }) })
  await queryCache.invalidate(hnoteKeys.all)
})

export const useHnote = (id: () => string) =>
  createQuery<Hnote>(() => ({ key: hnoteKeys.detail(id()), enabled: !!id(), staleTime: 0, refetchOnFocus: true, refetchInterval: () => 15_000, fn: () => apiFetch<Hnote>(apiBaseUrl(), `/api/hnotes/${id()}`) }))

export const useHnotePages = (id: () => string) =>
  createQuery<HnotePage[]>(() => {
    const hnoteId = id()
    return { key: hnoteKeys.pages(hnoteId), enabled: !!hnoteId, staleTime: 0, refetchOnFocus: true, refetchInterval: () => 15_000, fn: () => apiFetch<HnotePage[]>(apiBaseUrl(), `/api/hnotes/${hnoteId}/pages`) }
  })

// ── connections (server) ───────────────────────────────────────────────────

export type Connection = {
  id: string
  application: string
  scopes: string[]
  displayName: string | null
  tokenExpiresAt: string | null
  workspace: string | null
  createdAt: string
  updatedAt: string
}

export const connectionKeys = { all: ['connections'] as const }

// WAB-179: after Connect the consent flow finishes in the system browser, and
// switching back fires no reliable focus event, so poll until the row shows up
// and give up after the backend's OAuth state TTL.
export const CONNECT_POLL_INTERVAL_MS = 2_000
export const CONNECT_POLL_TIMEOUT_MS = 5 * 60_000

/** "Poll /api/connections until an `application` row exists" — set on Connect. */
export type ConnectionWait = { application: string; startedAt: number }

export function hasConnection(rows: Connection[] | undefined, application: string): boolean {
  return !!rows?.some((c) => c.application === application)
}

export function connectionsPollInterval(wait: ConnectionWait | null | undefined, rows: Connection[] | undefined, now: number = Date.now()): number | false {
  if (!wait) return false
  if (hasConnection(rows, wait.application)) return false
  if (now - wait.startedAt >= CONNECT_POLL_TIMEOUT_MS) return false
  return CONNECT_POLL_INTERVAL_MS
}

export const useConnections = (wait: () => ConnectionWait | null) =>
  createQuery<Connection[]>(() => {
    const pending = wait()
    return {
      key: connectionKeys.all,
      fn: () => apiFetch<Connection[]>(apiBaseUrl(), '/api/connections'),
      refetchInterval: (rows) => connectionsPollInterval(pending, rows),
    }
  })

export const deleteConnection = new Mutation(async (id: string) => {
  await apiFetch<{ id: string }>(apiBaseUrl(), `/api/connections/${id}`, { method: 'DELETE' })
  void queryCache.invalidate(connectionKeys.all)
})

// ── searchable entities (spotlight, link picker, link labels) ──────────────

export type SearchableGroup = { type: EntityType; items: { id: string; label: string }[] }

export function searchableGroups(notes: readonly Note[], hnotes: readonly Hnote[]): SearchableGroup[] {
  return [
    { type: 'note', items: notes.map((n) => ({ id: n.id, label: n.title })) },
    { type: 'hnote', items: hnotes.map((h) => ({ id: h.id, label: h.title ?? 'Untitled' })) },
  ]
}

export function labelFor(groups: SearchableGroup[], type: EntityType, id: string): string {
  const group = groups.find((g) => g.type === type)
  return group?.items.find((i) => i.id === id)?.label ?? `${type} (${id.slice(0, 8)})`
}
