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
    header.append(title, button('close preview', '×', close)); root.append(header, reader.dom)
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
  const media = target.kind === 'video' ? 'video' : 'image'
  let canceled = false, opened = false
  const pending = document.createElement('div'); pending.className = 'attachment-image-loading-dialog'; pending.textContent = `Opening ${media}…`
  document.body.append(pending)
  const close = () => { canceled = true; pending.remove(); if (opened) closeEmbedLightbox() }
  pending.append(button(`cancel opening ${media}`, 'cancel', close))
  void acquireAttachment(target).then(resource => {
    pending.remove()
    if (canceled) { resource.release(); return }
    opened = true
    openEmbedLightbox({ kind: media, src: resource.src, label: resource.data?.name ?? target.label, share: () => shareAttachment(target), onClose: () => { resource.release(); onClose?.() } })
  }).catch(error => { if (!canceled) { pending.textContent = attachmentMessage(error); pending.append(button(`retry ${media} preview`, 'retry', () => { close(); openAttachment(target, onClose) }), button('close preview', 'Close', close)) } })
  return close
}

const renderEmbed: EmbedRenderer = target => {
  if (target.kind === 'pdf') {
    const reader = createPdfReader(target, { onExpand: () => openAttachment({ ...target, src: target.src.split('#')[0] + '#page=' + pdfPosition(target.src).page }, () => reader.goTo(pdfPosition(target.src).page)) })
    reader.dom.classList.add('cm-file-embed-frame')
    return { dom: reader.dom, open: () => openAttachment(target), destroy: reader.destroy }
  }
  const video = target.kind === 'video', media = video ? 'video' : 'image'
  const dom = document.createElement('div'); dom.className = 'attachment-' + media
  const element = video ? document.createElement('video') : document.createElement('img')
  element.className = 'cm-file-embed-' + (video ? 'video' : 'img')
  if (element instanceof HTMLVideoElement) { element.controls = true; element.playsInline = true; element.preload = 'metadata'; element.setAttribute('aria-label', target.label || 'video') }
  else { element.alt = target.label; element.draggable = false }
  const status = document.createElement('div'); status.className = 'attachment-status'; status.setAttribute('role', 'status')
  dom.append(element, status)
  let disposed = false, attempt = 0, release: (() => void) | undefined
  const open = () => { if (element instanceof HTMLVideoElement) element.pause(); openAttachment(target) }
  element.addEventListener('mousedown', event => { if (!video && (event as MouseEvent).button === 0) event.preventDefault() })
  element.addEventListener('click', event => { if (video) return; event.preventDefault(); event.stopPropagation(); open() })
  async function load() {
    const version = ++attempt; release?.(); release = undefined
    status.hidden = false; status.textContent = `loading ${media}…`
    try {
      const resource = await acquireAttachment(target)
      if (disposed || version !== attempt) { resource.release(); return }
      release = resource.release
      const ready = () => { status.hidden = true; dom.dataset.ready = 'true' }
      if (element instanceof HTMLVideoElement) element.onloadedmetadata = ready
      else element.onload = ready
      element.onerror = () => fail(new Error(video ? 'this video could not be played. retry or save the original to open it in another app.' : 'image unavailable. retry when connected.'))
      element.src = resource.src
    } catch (error) { if (!disposed && version === attempt) fail(error) }
  }
  function fail(error: unknown) { status.hidden = false; status.textContent = attachmentMessage(error); status.append(button(`retry ${media}`, 'retry', () => { void load() })); if (video) status.append(button('Save original video', 'Save original', () => { void shareAttachment(target).catch(error => { status.textContent = attachmentMessage(error) }) })); dom.dataset.ready = 'false' }
  const retryUnavailable = () => { if (dom.dataset.ready !== 'true') void load() }
  window.addEventListener('twozero:attachments-changed', retryUnavailable)
  void load()
  return { dom, open, destroy() { disposed = true; attempt++; element.onload = element.onerror = null; if (element instanceof HTMLVideoElement) { element.onloadedmetadata = null; element.pause(); element.removeAttribute('src'); element.load() } release?.(); window.removeEventListener('twozero:attachments-changed', retryUnavailable) } }
}
export function attachmentPreviewExtension(base: string, files: readonly FileAsset[] = []) { return fileEmbedPreviewExtension(base, { render: renderEmbed, files }) }
