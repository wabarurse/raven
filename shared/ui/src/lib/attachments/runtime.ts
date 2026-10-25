import { attachmentBytes, attachmentId, type AttachmentTarget } from '@notes-engine/attachments'

export type AttachmentData = { bytes: Uint8Array; mime: string; name: string }
type Platform = {
  load: (target: AttachmentTarget) => Promise<AttachmentData>
  share?: (target: AttachmentTarget) => Promise<void>
  copy?: (text: string) => Promise<void>
}
let platform: Platform = { load: attachmentBytes }
export function configureAttachments(next: Platform) { platform = next }

type Resource = { src: string; data?: AttachmentData; release: () => void }
const resources = new Map<string, { refs: number; promise: Promise<Omit<Resource, 'release'>> }>()
/** One transfer/object URL per active file, shared by embeds and expanded readers. */
export async function acquireAttachment(target: AttachmentTarget): Promise<Resource> {
  const src = target.src.split('#')[0], id = attachmentId(src)
  if (!id) return { src, release() {} }
  const key = 'file:' + id
  let entry = resources.get(key)
  if (!entry) {
    entry = { refs: 0, promise: platform.load(target).then(data => ({ data, src: URL.createObjectURL(new Blob([new Uint8Array(data.bytes)], { type: data.mime })) })) }
    resources.set(key, entry)
  }
  entry.refs++
  let released = false
  const release = () => {
    if (released) return
    released = true
    if (--entry!.refs === 0) {
      resources.delete(key)
      void entry!.promise.then(resource => URL.revokeObjectURL(resource.src), () => {})
    }
  }
  try { return { ...await entry.promise, release } } catch (error) { release(); throw error }
}
export async function copyAttachmentText(text: string): Promise<void> {
  if (platform.copy) return platform.copy(text)
  await navigator.clipboard.writeText(text)
}
export async function shareAttachment(target: AttachmentTarget): Promise<void> {
  if (platform.share) return platform.share(target)
  const resource = await acquireAttachment(target)
  const link = document.createElement('a')
  link.href = resource.src
  link.download = resource.data?.name ?? target.label
  link.click()
  // The download starts asynchronously after the click; keep the URL alive until then.
  setTimeout(resource.release, 1000)
}
export const attachmentMessage = (error: unknown) => error instanceof Error ? error.message : 'Attachment unavailable. Retry when connected.'

export function button(label: string, text: string, action: () => void): HTMLButtonElement {
  const element = document.createElement('button')
  element.type = 'button'; element.title = label; element.setAttribute('aria-label', label); element.textContent = text
  element.addEventListener('click', event => { event.preventDefault(); event.stopPropagation(); action() })
  return element
}
