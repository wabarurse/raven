import { app, net, protocol } from 'electron'
import { promises as fs } from 'fs'
import { dirname, join, normalize } from 'path'
import { pathToFileURL } from 'url'

/**
 * Local blob cache for file bytes, mirroring the server's MinIO key layout
 * (files/{id}/original.ext, files/{id}/thumbnail.png) under userData/blobs.
 * Renders to the UI through the privileged `twozero-blob://` scheme so cached
 * files display offline without file:// CSP friction. Reachable from the
 * renderer over IPC (see index.ts / preload).
 */

export const BLOB_SCHEME = 'twozero-blob'

function blobRoot(): string {
  // Match the DB's IS_DEV isolation so cached dev blobs stay separate from prod.
  const dir = process.env.IS_DEV === 'true' ? 'blobs-dev' : 'blobs'
  return join(app.getPath('userData'), dir)
}

// Resolve a caller-supplied relative path safely inside the blob root.
function blobPath(rel: string): string {
  const clean = normalize(rel).replace(/^(\.\.(\/|\\|$))+/, '')
  return join(blobRoot(), clean)
}

export function blobLocalUri(rel: string): string {
  return `${BLOB_SCHEME}://local/${rel.split('/').map(encodeURIComponent).join('/')}`
}

export async function blobHas(rel: string): Promise<boolean> {
  try {
    await fs.access(blobPath(rel))
    return true
  } catch {
    return false
  }
}

export async function blobWriteBytes(rel: string, bytes: Uint8Array): Promise<void> {
  const p = blobPath(rel)
  await fs.mkdir(dirname(p), { recursive: true })
  await fs.writeFile(p, bytes)
}

export async function blobReadBytes(rel: string): Promise<Uint8Array | null> {
  try {
    return new Uint8Array(await fs.readFile(blobPath(rel)))
  } catch {
    return null
  }
}

export async function blobDownloadFromUrl(url: string, rel: string): Promise<void> {
  const res = await net.fetch(url)
  if (!res.ok) throw new Error(`blob download failed (${res.status}): ${url}`)
  const bytes = new Uint8Array(await res.arrayBuffer())
  await blobWriteBytes(rel, bytes)
}

export async function blobUploadTo(url: string, rel: string, contentType: string): Promise<void> {
  const bytes = await blobReadBytes(rel)
  if (!bytes) return // row says dirty but blob vanished — nothing to upload
  const res = await net.fetch(url, {
    method: 'PUT',
    // Uint8Array is a valid fetch body at runtime; the cast sidesteps TS 5.7's
    // generic ArrayBufferLike vs BodyInit friction.
    body: bytes as unknown as BodyInit,
    headers: { 'Content-Type': contentType || 'application/octet-stream' },
  })
  if (!res.ok) throw new Error(`blob upload failed (${res.status}): ${url}`)
}

export async function blobRemove(rel: string): Promise<void> {
  try {
    await fs.unlink(blobPath(rel))
  } catch {
    // already gone — fine
  }
}

/** Register the privileged scheme. Must run before app 'ready'. */
export function registerBlobScheme(): void {
  protocol.registerSchemesAsPrivileged([
    {
      scheme: BLOB_SCHEME,
      privileges: { standard: true, secure: true, supportFetchAPI: true, stream: true, bypassCSP: true },
    },
  ])
}

/** Wire the scheme handler. Must run after app 'ready'. */
export function handleBlobScheme(): void {
  protocol.handle(BLOB_SCHEME, (request) => {
    const { pathname } = new URL(request.url)
    const rel = decodeURIComponent(pathname).replace(/^\//, '')
    return net.fetch(pathToFileURL(blobPath(rel)).toString())
  })
}
