import { fileEmbedPreviewExtension, type EmbedRenderer } from '@notes-engine/fileEmbedPreviewExtension'
import { openEmbedLightbox, closeEmbedLightbox } from '@notes-engine/imageLightbox'
import type { FileAsset } from '@notes-engine/types'
import type { AttachmentTarget } from '@notes-engine/attachments'
import { acquireAttachment, attachmentMessage, button, shareAttachment } from './runtime'
import { createPdfReader, pdfPosition } from './pdfReader'
import './attachments.css'

let closePdf: (() => void) | undefined
export function openAttachment(target: AttachmentTarget, onClose?: () => void): () => void {
  closePdf?.(); closeEmbedLightbox()
  if (target.kind === 'pdf') {
    const previous = document.activeElement as HTMLElement | null
    const root = document.createElement('div'); root.className = 'cm-embed-lightbox attachment-dialog'; root.dataset.embedKind = 'pdf'; root.setAttribute('role', 'dialog'); root.setAttribute('aria-modal', 'true'); root.setAttribute('aria-label', 'PDF preview'); root.tabIndex = -1
    const header = document.createElement('div'); header.className = 'attachment-dialog-header'
    const title = document.createElement('span'); title.textContent = target.label
    const reader = createPdfReader(target, { expanded: true })
    const close = () => { if (!root.isConnected) return; reader.destroy(); root.remove(); closePdf = undefined; previous?.focus(); onClose?.() }
    closePdf = close
    header.append(title, button('Close preview', '×', close)); root.append(header, reader.dom)
    root.addEventListener('keydown', event => {
      if (event.key === 'Escape') { event.preventDefault(); close() }
      if (event.key === 'Tab') {
        const candidates = [...root.querySelectorAll<HTMLElement>('button:not(:disabled),input,summary,[tabindex="0"]')].filter(item => item.getClientRects().length)
        const first = candidates[0], last = candidates.at(-1)
        if (event.shiftKey && (document.activeElement === first || document.activeElement === root)) { event.preventDefault(); last?.focus() }
        else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first?.focus() }
      }
    })
    document.body.append(root); root.focus(); return close
  }
  let canceled = false, opened = false
  const pending = document.createElement('div'); pending.className = 'attachment-image-loading-dialog'; pending.textContent = 'Opening image…'
  document.body.append(pending)
  const close = () => { canceled = true; pending.remove(); if (opened) closeEmbedLightbox() }
  pending.append(button('Cancel opening image', 'Cancel', close))
  void acquireAttachment(target).then(resource => {
    pending.remove()
    if (canceled) { resource.release(); return }
    opened = true
    openEmbedLightbox({ kind: 'image', src: resource.src, label: resource.data?.name ?? target.label, share: () => shareAttachment(target), onClose: () => { resource.release(); onClose?.() } })
  }).catch(error => { if (!canceled) { pending.textContent = attachmentMessage(error); pending.append(button('Retry image preview', 'Retry', () => { close(); openAttachment(target, onClose) }), button('Close preview', 'Close', close)) } })
  return close
}

const renderEmbed: EmbedRenderer = target => {
  if (target.kind === 'pdf') {
    const reader = createPdfReader(target, { onExpand: () => openAttachment({ ...target, src: target.src.split('#')[0] + '#page=' + pdfPosition(target.src).page }, () => reader.goTo(pdfPosition(target.src).page)) })
    reader.dom.classList.add('cm-file-embed-frame')
    return { dom: reader.dom, open: () => openAttachment(target), destroy: reader.destroy }
  }
  const dom = document.createElement('div'); dom.className = 'attachment-image'
  const image = document.createElement('img'); image.className = 'cm-file-embed-img'; image.alt = target.label; image.draggable = false
  const status = document.createElement('div'); status.className = 'attachment-status'; status.setAttribute('role', 'status')
  dom.append(image, status)
  let disposed = false, attempt = 0, release: (() => void) | undefined
  const open = () => { openAttachment(target) }
  image.addEventListener('mousedown', event => { if (event.button === 0) event.preventDefault() })
  image.addEventListener('click', event => { event.preventDefault(); event.stopPropagation(); open() })
  async function load() {
    const version = ++attempt; release?.(); release = undefined
    status.hidden = false; status.textContent = 'Loading image…'
    try {
      const resource = await acquireAttachment(target)
      if (disposed || version !== attempt) { resource.release(); return }
      release = resource.release
      image.onload = () => { status.hidden = true; dom.dataset.ready = 'true' }
      image.onerror = () => fail(new Error('Image unavailable. Retry when connected.'))
      image.src = resource.src
    } catch (error) { if (!disposed && version === attempt) fail(error) }
  }
  function fail(error: unknown) { status.hidden = false; status.textContent = attachmentMessage(error); status.append(button('Retry image', 'Retry', () => { void load() })); dom.dataset.ready = 'false' }
  const retryUnavailable = () => { if (dom.dataset.ready !== 'true') void load() }
  window.addEventListener('twozero:attachments-changed', retryUnavailable)
  void load()
  return { dom, open, destroy() { disposed = true; attempt++; image.onload = image.onerror = null; release?.(); window.removeEventListener('twozero:attachments-changed', retryUnavailable) } }
}
export function attachmentPreviewExtension(base: string, files: readonly FileAsset[] = []) { return fileEmbedPreviewExtension(base, { render: renderEmbed, files }) }
