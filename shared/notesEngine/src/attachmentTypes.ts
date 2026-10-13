/** Shared by upload, previews and catalogs; no platform or UI dependencies. */
export type AttachmentKind = 'image' | 'video' | 'pdf'
export const ATTACHMENT_ACCEPT = 'image/*,video/*,application/pdf'
export const MEDIA_ACCEPT = 'image/*,video/*'
const types: Record<string, string> = {
  pdf: 'application/pdf', png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg',
  gif: 'image/gif', webp: 'image/webp', svg: 'image/svg+xml', avif: 'image/avif',
  mp4: 'video/mp4', m4v: 'video/mp4', mov: 'video/quicktime', webm: 'video/webm', ogv: 'video/ogg',
}
export function inferredMime(name: string, mime?: string): string {
  if (mime && mime.toLowerCase() !== 'application/octet-stream') return mime.toLowerCase()
  return types[name.split(/[?#]/)[0].split('.').at(-1)?.toLowerCase() ?? ''] ?? 'application/octet-stream'
}
export function attachmentKind(mime: string, name = ''): AttachmentKind | null {
  const type = inferredMime(name, mime)
  if (type.startsWith('video/')) return 'video'
  if (type.startsWith('image/')) return 'image'
  return type === 'application/pdf' ? 'pdf' : null
}
