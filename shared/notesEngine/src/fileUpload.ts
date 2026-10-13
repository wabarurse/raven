import { getReadUriBytes } from './local/adapter'
import { attachmentKind, inferredMime } from './attachmentTypes'

export type UploadInput = File | { uri: string; name: string; type?: string }
// Keep video imports within the existing sync blob endpoint's limit.
export const MAX_VIDEO_BYTES = 64 * 1024 * 1024
function checkSize(name: string, mime: string, size: number) {
  if (attachmentKind(mime, name) === 'video' && size > MAX_VIDEO_BYTES) throw new Error('Videos must be 64 MB or smaller.')
}

/** Both UIs use the same MIME inference, size check and injected native reader. */
export async function readUpload(input: UploadInput): Promise<{ name: string; mime: string; bytes: Uint8Array }> {
  const mime = inferredMime(input.name, input.type)
  let bytes: Uint8Array
  if ('arrayBuffer' in input && !('uri' in input)) {
    checkSize(input.name, mime, input.size)
    bytes = new Uint8Array(await input.arrayBuffer())
  } else {
    const read = getReadUriBytes()
    if (!read) throw new Error('readUriBytes not configured for this platform')
    bytes = await read((input as { uri: string }).uri)
  }
  checkSize(input.name, mime, bytes.length)
  return { name: input.name, mime, bytes }
}
