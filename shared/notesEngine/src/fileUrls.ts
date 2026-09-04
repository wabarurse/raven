export const stableFileUrl = (base: string, id: string): string =>
  `${base}/api/files/${id}/content`

export const stableThumbnailUrl = (base: string, id: string): string =>
  `${base}/api/files/${id}/thumbnail`

// Old notes may have hardcoded MinIO presigned URLs (e.g. http://10.0.x.x:19000/bucket/files/{uuid}/...).
const MINIO_FILE_RE = /\/files\/([0-9a-f-]{36})\/(original\.[a-z0-9]+|thumbnail\.png)/i
const PROXY_FILE_RE = /\/api\/files\/([0-9a-f-]{36})\/(content|thumbnail)/i

/**
 * Return the local-cache path for an original file URL. Stable proxy URLs do
 * not carry the extension, so use the display name stored alongside the URL.
 * The path mirrors the one used by local/repo and by the sync pull worker.
 */
export function cachedOriginalRel(url: string, name: string): string | null {
  const proxy = PROXY_FILE_RE.exec(url)
  if (!proxy || proxy[2].toLowerCase() !== 'content') return null

  const cleanName = name.replace(/^📄\s*/, '')
  const dot = cleanName.lastIndexOf('.')
  const candidate = dot >= 0 ? cleanName.slice(dot + 1).toLowerCase() : ''
  const ext = /^[a-z0-9]{1,8}$/.test(candidate) ? candidate : 'bin'
  return `files/${proxy[1]}/original.${ext}`
}

/** Rewrites legacy MinIO or cross-environment proxy URLs to the current API base. */
export function resolveFileUrl(url: string, base: string): string {
  if (!url) return url
  if (url.startsWith('/api/files/')) return `${base}${url}`

  const minio = MINIO_FILE_RE.exec(url)
  if (minio) {
    return minio[2].startsWith('thumbnail')
      ? stableThumbnailUrl(base, minio[1])
      : stableFileUrl(base, minio[1])
  }

  const proxy = PROXY_FILE_RE.exec(url)
  if (proxy) {
    return proxy[2] === 'thumbnail'
      ? stableThumbnailUrl(base, proxy[1])
      : stableFileUrl(base, proxy[1])
  }

  return url
}
