import { Directory, File, Paths } from 'expo-file-system'

/**
 * On-device blob store for hnote binary data (PKDrawing blobs, preview PNGs,
 * PDF backgrounds, image layers). Blobs live as plain files under the app's
 * document directory — not SQLite BLOBs (drawings run to MBs) — with relative
 * paths mirroring the server's MinIO key layout exactly, so the sync engine
 * derives an upload key from a local path with zero mapping:
 *
 *   hnotes/{hnoteId}/pages/{pageId}/drawing
 *   hnotes/{hnoteId}/pages/{pageId}/preview.png
 *   hnotes/{hnoteId}/pages/{pageId}/background.png
 *   hnotes/{hnoteId}/pages/{pageId}/images/{imageId}.png
 */

const ROOT = 'hnotes'

export function drawingRel(hnoteId: string, pageId: string) {
  return `${ROOT}/${hnoteId}/pages/${pageId}/drawing`
}
export function previewRel(hnoteId: string, pageId: string) {
  return `${ROOT}/${hnoteId}/pages/${pageId}/preview.png`
}
export function backgroundRel(hnoteId: string, pageId: string) {
  return `${ROOT}/${hnoteId}/pages/${pageId}/background.png`
}
export function imageRel(hnoteId: string, pageId: string, imageId: string) {
  return `${ROOT}/${hnoteId}/pages/${pageId}/images/${imageId}.png`
}
export function pageDirRel(hnoteId: string, pageId: string) {
  return `${ROOT}/${hnoteId}/pages/${pageId}`
}
export function hnoteDirRel(hnoteId: string) {
  return `${ROOT}/${hnoteId}`
}

function fileFor(rel: string): File {
  return new File(Paths.document, rel)
}

function dirFor(rel: string): Directory {
  return new Directory(Paths.document, rel)
}

/** Absolute file:// URI for a stored blob (no cache-buster). */
export function blobUri(rel: string): string {
  return fileFor(rel).uri
}

/**
 * file:// URI with a ?v= cache-buster derived from updated_at. Consumers that
 * key caches on the URL string (RN <Image>, the native page view's background
 * loader) see a "new" URL when the blob is rewritten in place. Native file
 * loading strips the query before hitting the filesystem.
 */
export function blobUrl(rel: string, version: string): string {
  return `${fileFor(rel).uri}?v=${encodeURIComponent(version)}`
}

function ensureParentDir(rel: string): void {
  const lastSlash = rel.lastIndexOf('/')
  if (lastSlash <= 0) return
  const parent = dirFor(rel.slice(0, lastSlash))
  if (!parent.exists) parent.create({ intermediates: true })
}

/** Move a file already on disk (e.g. a native export in tmp) into the store. */
export function moveIntoStore(srcUri: string, rel: string): void {
  ensureParentDir(rel)
  const dest = fileFor(rel)
  if (dest.exists) dest.delete()
  new File(srcUri).move(dest)
}

/** Copy an external file (picker asset, another blob) into the store. */
export function copyIntoStore(srcUri: string, rel: string): void {
  ensureParentDir(rel)
  const dest = fileFor(rel)
  if (dest.exists) dest.delete()
  new File(srcUri).copy(dest)
}

export function writeBase64(rel: string, base64: string): void {
  ensureParentDir(rel)
  fileFor(rel).write(base64, { encoding: 'base64' })
}

export function blobExists(rel: string): boolean {
  return fileFor(rel).exists
}

export function deleteBlob(rel: string): void {
  const file = fileFor(rel)
  if (file.exists) file.delete()
}

/** Recursively delete a directory subtree (page dir, whole hnote dir). */
export function deleteDir(rel: string): void {
  const dir = dirFor(rel)
  if (dir.exists) dir.delete()
}

/** Relocate a page's whole blob dir when the page moves to another hnote. */
export function movePageDir(fromHnoteId: string, toHnoteId: string, pageId: string): void {
  const src = dirFor(pageDirRel(fromHnoteId, pageId))
  if (!src.exists) return
  const destParent = dirFor(`${ROOT}/${toHnoteId}/pages`)
  if (!destParent.exists) destParent.create({ intermediates: true })
  const dest = dirFor(pageDirRel(toHnoteId, pageId))
  if (dest.exists) dest.delete()
  src.move(dest)
}

/** Copy a page's blob dir for page duplication (new page gets fresh ids). */
export function copyPageBlob(
  srcRel: string,
  destRel: string,
): boolean {
  const src = fileFor(srcRel)
  if (!src.exists) return false
  ensureParentDir(destRel)
  const dest = fileFor(destRel)
  if (dest.exists) dest.delete()
  src.copy(dest)
  return true
}
