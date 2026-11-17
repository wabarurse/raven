// Handwritten-note file chores shared by the editor and the page manager:
// picked files into temp files the native side can read, and PDF exports.
import { cacheUrl } from '@mobile/lib/files'
import { toBase64, twozeroNative, hnoteCanvas } from '@mobile/lib/native'
import type { HnotePage } from './types'

/** Write a picked File to a temp file:// URL (PDFKit and the blob store read paths, not bytes). */
export async function fileToTemp(file: File, name = file.name): Promise<string> {
  const { url } = await twozeroNative().tempWrite({ name: `${Date.now()}-${name.replace(/[/\\]/g, '_')}`, base64: toBase64(new Uint8Array(await file.arrayBuffer())) })
  return url
}

/** file:// URL stripped of its ?v= cache-buster, for handing to native code. */
export const rawPath = (url: string | null) => (url ? url.split('?')[0] : '')

/** Compose pages (their preview composites, else backgrounds) into one PDF and
 * open the share sheet. An infinite note's single tall preview is tiled into
 * US-Letter pages (`tile`) rather than shrunk onto one. */
export async function sharePagesAsPdf(pages: HnotePage[], filename: string, options: { tile?: boolean } = {}): Promise<void> {
  const sorted = [...pages].sort((a, b) => a.position - b.position)
  // Each share owns its directory, so delayed cleanup cannot delete a newer
  // export with the same visible filename.
  const exportDir = cacheUrl(`hnote-export-${crypto.randomUUID()}`)
  const outputPath = `${exportDir}/${encodeURIComponent(filename.replace(/[/\\]/g, '_'))}`
  const native = twozeroNative()
  try {
    const { url } = await hnoteCanvas().exportPagesToPdf({
      pages: sorted.map((p) => ({ previewPath: rawPath(p.previewUrl), backgroundPath: rawPath(p.backgroundUrl), tile: options.tile === true })),
      outputPath,
    })
    await native.share({ url, mime: 'application/pdf' })
  } finally {
    // Dismissal returns control immediately; deleting a PDF is background work.
    void native.fileRemove({ url: exportDir }).catch(() => {})
  }
}

/** Natural size of a picked image (for its aspect ratio on the page). */
export async function imageSize(file: File): Promise<{ width: number; height: number }> {
  const url = URL.createObjectURL(file)
  try {
    const image = new Image()
    image.src = url
    await image.decode()
    return { width: image.naturalWidth, height: image.naturalHeight }
  } finally {
    URL.revokeObjectURL(url)
  }
}
