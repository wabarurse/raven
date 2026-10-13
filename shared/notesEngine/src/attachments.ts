import type { FileAsset } from './types'
import { getBaseUrl, getBlobs, getSql, notifyRemoteChange } from './local/adapter'
import { getFile, originalRel } from './local/repo'
import { cachedOriginalRel, resolveFileUrl } from './fileUrls'

import { attachmentKind, type AttachmentKind } from './attachmentTypes'

export type AttachmentTarget = { src: string; label: string; kind: AttachmentKind }
export type AttachmentPosition = { page: number; selection?: [number, number]; text?: string }

export function attachmentId(url: string): string | null {
  return /^(?:file:)([\w-]+)(?:#|$)/.exec(url)?.[1]
    ?? /\/(?:api\/)?files\/([\w-]+)\/(?:content|original\.[a-z0-9]+)(?:[?#]|$)/i.exec(url)?.[1] ?? null
}
export function attachmentPosition(url: string): AttachmentPosition {
  const params = new URLSearchParams(url.split('#')[1] ?? '')
  const value = Number(params.get('page'))
  const page = Number.isSafeInteger(value) && value > 0 ? value : 1
  const range = (params.get('selection') ?? '').split(',').map(Number)
  return { page, ...(range.length === 2 && range.every(Number.isSafeInteger) && range[0] >= 0 && range[1] > range[0] ? { selection: range as [number, number] } : {}), ...(params.get('text') ? { text: params.get('text')! } : {}) }
}
export function attachmentTarget(file: Pick<FileAsset, 'url' | 'name' | 'mimeType'>, fragment = ''): AttachmentTarget {
  return { src: file.url + fragment, label: file.name, kind: attachmentKind(file.mimeType, file.name) ?? 'image' }
}
const cleanLabel = (name: string) => name.replace(/[\[\]|\r\n]/g, ' ').trim()
export function attachmentLink(target: AttachmentTarget, position?: AttachmentPosition): string {
  const id = attachmentId(target.src)
  const params = new URLSearchParams()
  if (position) {
    params.set('page', String(position.page))
    if (position.selection) params.set('selection', position.selection.join(','))
    if (position.text) params.set('text', position.text)
  }
  const suffix = params.size ? '#' + params.toString() : ''
  const label = cleanLabel(target.label) + (position ? ', page ' + position.page : '')
  return id ? `[[file:${id}${suffix}|${label}]]` : `[${label}](${target.src.split('#')[0]}${suffix})`
}
export function attachmentMarkdown(file: Pick<FileAsset, 'name' | 'url' | 'mimeType'>): string {
  const name = cleanLabel(file.name)
  const url = file.url.replace(/\s/g, encodeURIComponent)
  if (attachmentKind(file.mimeType, file.name) === 'video') return `![${name}](${url} "video")`
  return file.mimeType === 'application/pdf' || /\.pdf$/i.test(file.name)
    ? `![📄 ${name}](${url} "open:${url}")` : `![${name}](${url})`
}

const downloads = new Map<string, Promise<string>>()
/** File bytes stay local-first. Cache paths use stored extensions, never a renamed display label. */
export async function attachmentLocalFile(target: AttachmentTarget): Promise<{ uri: string; rel: string; file: FileAsset | null }> {
  const id = attachmentId(target.src)
  const file = id ? await getFile(id) : null
  const row = id ? await getSql().get<{ ext: string }>('SELECT ext FROM files WHERE id = ? AND is_deleted = 0', [id]) : undefined
  const rel = row ? originalRel(id!, row.ext) : cachedOriginalRel(target.src, target.label)
  if (!rel || (id && !file)) throw new Error('This attachment is not available locally yet. Sync and retry.')
  const blobs = getBlobs()
  if (!await blobs.has(rel)) {
    let pending = downloads.get(rel)
    if (!pending) {
      pending = (async () => {
        await blobs.downloadFromUrl(resolveFileUrl(file?.url ?? target.src.split('#')[0], getBaseUrl()), rel)
        if (!await blobs.has(rel)) throw new Error('The attachment download did not finish. Retry when connected.')
        if (id) await getSql().run('UPDATE files SET storage_cached = 1 WHERE id = ? AND is_deleted = 0', [id])
        notifyRemoteChange()
        return rel
      })().finally(() => downloads.delete(rel))
      downloads.set(rel, pending)
    }
    await pending
  }
  return { uri: blobs.localUri(rel), rel, file }
}
export async function attachmentBytes(target: AttachmentTarget): Promise<{ bytes: Uint8Array; mime: string; name: string }> {
  const { rel, file } = await attachmentLocalFile(target)
  const bytes = await getBlobs().readBytes(rel)
  if (!bytes) throw new Error('The attachment is not downloaded. Retry when connected.')
  return { bytes, mime: file?.mimeType ?? (target.kind === 'pdf' ? 'application/pdf' : target.kind === 'video' ? 'video/mp4' : 'image/png'), name: file?.name ?? target.label }
}
