// Full-screen preview for note embeds: zoomable images/PDFs and native video controls.
//
// Clicking a rendered image used to drop the cursor into its line, which
// collapsed the widget back to the raw `![...](...)` link. Instead the click
// opens this overlay: wheel (proportional, WAB-198) / buttons / keyboard zoom, drag to pan, Escape,
// the ✕ button or a click on the backdrop closes it. One overlay at a time.
// DOM-only by nature; it is only ever imported by the CodeMirror widget.

export type LightboxTarget = (
  | { kind: 'image'; src: string; label: string }
  | { kind: 'pdf'; src: string; label: string }
  | { kind: 'video'; src: string; label: string }
) & {
  onClose?: () => void
  share?: () => Promise<void>
  /**
   * The top-right zoom / share / close buttons. Defaults to the page-wide
   * setting (`configureImageLightbox`, true unless an app turns it off).
   */
  toolbar?: boolean
}

let imageToolbar = true
/**
 * App-wide default for image previews. The phone turns the top-right buttons
 * off: they sit under the status bar and notch where taps never reach them.
 * Pinch, double-tap, drag, Escape and a tap on the backdrop still work. PDF
 * and video previews keep their buttons.
 */
export function configureImageLightbox(options: { toolbar: boolean }): void {
  imageToolbar = options.toolbar
}

const ZOOM_STEP = 1.25
const MIN_SCALE = 0.25
const MAX_SCALE = 8

// WAB-198 — wheel sensitivity. Every wheel event used to apply the full 25%
// button step, but Chromium (and any trackpad) delivers one physical scroll as
// a burst of events, so a single flick ran from 25% straight to 800%. The wheel
// now zooms in proportion to the scrolled distance: one 100px notch is ~10%,
// a trackpad's many tiny deltas add up to the same, and no single event can do
// more than one button step however large its delta is.
const WHEEL_ZOOM_PER_PIXEL = 0.001
const WHEEL_LINE_PX = 40 // deltaMode 1 (DOM_DELTA_LINE, Firefox) → px
const WHEEL_PAGE_PX = 800 // deltaMode 2 (DOM_DELTA_PAGE) → px

/** Multiplicative zoom factor for one wheel event; >1 zooms in (scroll up), <1 out. */
export function wheelZoomFactor(e: { deltaY: number; deltaMode?: number }): number {
  const px =
    e.deltaMode === 1 ? e.deltaY * WHEEL_LINE_PX : e.deltaMode === 2 ? e.deltaY * WHEEL_PAGE_PX : e.deltaY
  if (!Number.isFinite(px) || px === 0) return 1
  return Math.min(ZOOM_STEP, Math.max(1 / ZOOM_STEP, Math.exp(-px * WHEEL_ZOOM_PER_PIXEL)))
}

const BUTTON_CSS =
  'appearance:none;border:1px solid #3f3f3f;background:#262626;color:#e5e5e5;border-radius:6px;' +
  'min-width:32px;height:32px;padding:0 10px;font:13px/1 system-ui,sans-serif;cursor:pointer;'

let current: { root: HTMLElement; close: () => void } | null = null

export function closeEmbedLightbox(): void {
  current?.close()
}

export function openEmbedLightbox(target: LightboxTarget): HTMLElement {
  closeEmbedLightbox()
  const previouslyFocused = document.activeElement as HTMLElement | null

  const root = document.createElement('div')
  root.className = 'cm-embed-lightbox'
  root.dataset.embedKind = target.kind
  root.setAttribute('role', 'dialog')
  root.setAttribute('aria-modal', 'true')
  root.setAttribute('aria-label', target.kind === 'pdf' ? 'pdf preview' : target.kind === 'video' ? 'video preview' : 'image preview')
  root.tabIndex = -1
  root.style.cssText =
    'position:fixed;inset:0;z-index:10000;background:rgba(0,0,0,0.92);display:flex;' +
    'align-items:center;justify-content:center;overflow:hidden;user-select:none;outline:none;'

  const content: HTMLImageElement | HTMLIFrameElement | HTMLVideoElement =
    target.kind === 'pdf' ? document.createElement('iframe') : target.kind === 'video' ? document.createElement('video') : document.createElement('img')
  if (content instanceof HTMLImageElement) {
    content.className = 'cm-embed-lightbox-img'
    content.alt = target.label
    content.draggable = false
    content.style.cssText =
      'max-width:92vw;max-height:88vh;object-fit:contain;transform-origin:center center;cursor:grab;' +
      'transition:transform 60ms linear;'
  } else if (content instanceof HTMLVideoElement) {
    content.className = 'cm-embed-lightbox-video'
    content.controls = true; content.playsInline = true; content.preload = 'metadata'
    content.setAttribute('aria-label', target.label || 'video')
    content.style.cssText = 'width:92vw;height:80vh;object-fit:contain;'
  } else {
    content.className = 'cm-embed-lightbox-frame'
    content.title = target.label || 'pdf preview'
    content.style.cssText =
      'width:92vw;height:88vh;border:none;background:#fff;border-radius:6px;transform-origin:center center;'
  }
  content.src = target.src
  root.appendChild(content)

  // Toolbar: zoom out · 100% · zoom in · reset · close
  const bar = document.createElement('div')
  bar.className = 'cm-embed-lightbox-toolbar'
  bar.style.cssText =
    'position:absolute;top:12px;right:12px;display:flex;gap:6px;align-items:center;z-index:1;'
  const button = (cls: string, text: string, title: string, onClick: () => void) => {
    const b = document.createElement('button')
    b.type = 'button'
    b.className = cls
    b.textContent = text
    b.title = title
    b.setAttribute('aria-label', title)
    b.style.cssText = BUTTON_CSS
    b.addEventListener('click', (e) => {
      e.stopPropagation()
      onClick()
    })
    bar.appendChild(b)
    return b
  }
  const zoomLabel = document.createElement('span')
  zoomLabel.className = 'cm-embed-lightbox-zoom'
  zoomLabel.style.cssText = 'color:#a3a3a3;font:12px/1 system-ui,sans-serif;min-width:44px;text-align:center;'

  let scale = 1
  let tx = 0
  let ty = 0
  const apply = () => {
    content.style.transform = `translate(${tx}px, ${ty}px) scale(${scale})`
    zoomLabel.textContent = `${Math.round(scale * 100)}%`
    root.dataset.scale = String(scale)
  }
  const zoomBy = (factor: number) => {
    scale = Math.round(Math.min(MAX_SCALE, Math.max(MIN_SCALE, scale * factor)) * 10000) / 10000
    apply()
  }
  const reset = () => {
    scale = 1
    tx = 0
    ty = 0
    apply()
  }

  if (target.toolbar ?? (target.kind !== 'image' || imageToolbar)) {
    if (target.kind !== 'video') {
      button('cm-embed-lightbox-zoom-out', '−', 'zoom out', () => zoomBy(1 / ZOOM_STEP))
      bar.appendChild(zoomLabel)
      button('cm-embed-lightbox-zoom-in', '+', 'zoom in', () => zoomBy(ZOOM_STEP))
      button('cm-embed-lightbox-zoom-reset', '1:1', 'reset zoom', reset)
    }
    if (target.share) button('cm-embed-lightbox-share', '↗', 'save or share ' + (target.kind === 'video' ? 'video' : 'image'), () => { void target.share!().catch(() => { zoomLabel.textContent = 'share failed'; if (!zoomLabel.isConnected) bar.prepend(zoomLabel) }) })
    button('cm-embed-lightbox-close', '✕', 'close preview', () => close())
    root.appendChild(bar)
  }

  if (target.label) {
    const caption = document.createElement('div')
    caption.className = 'cm-embed-lightbox-caption'
    caption.textContent = target.label
    caption.style.cssText =
      'position:absolute;bottom:12px;left:50%;transform:translateX(-50%);color:#d4d4d4;' +
      'font:12px/1.4 system-ui,sans-serif;background:rgba(0,0,0,0.5);padding:4px 10px;border-radius:6px;'
    root.appendChild(caption)
  }

  // Wheel zooms, drag pans, a plain click on the backdrop closes.
  root.addEventListener(
    'wheel',
    (e) => {
      if (target.kind === 'video') return
      e.preventDefault()
      zoomBy(wheelZoomFactor(e))
    },
    { passive: false },
  )
  let drag: { x: number; y: number; tx: number; ty: number; moved: boolean } | null = null
  root.addEventListener('mousedown', (e) => {
    if (target.kind === 'video' || e.button !== 0 || e.target !== content) return
    e.preventDefault()
    drag = { x: e.clientX, y: e.clientY, tx, ty, moved: false }
    content.style.cursor = 'grabbing'
  })
  const onMove = (e: MouseEvent) => {
    if (!drag) return
    const dx = e.clientX - drag.x
    const dy = e.clientY - drag.y
    if (Math.abs(dx) + Math.abs(dy) > 3) drag.moved = true
    tx = drag.tx + dx
    ty = drag.ty + dy
    apply()
  }
  const onUp = () => {
    if (!drag) return
    drag = null
    content.style.cursor = 'grab'
  }
  root.addEventListener('click', (e) => {
    if (e.target === root) close()
  })
  let ignoreDoubleClickUntil = 0
  content.addEventListener('dblclick', () => {
    if (target.kind === 'video' || Date.now() < ignoreDoubleClickUntil) return
    if (scale === 1) zoomBy(2)
    else reset()
  })
  // Touch gestures are independent of desktop mouse dragging. Native pinch
  // must scale the image rather than the entire editor WebView.
  if (target.kind !== 'video') content.style.touchAction = 'none'
  let touchMoved = false, pinching = false
  let lastTap: { at: number; x: number; y: number } | null = null
  const touches = new Map<number, { x: number; y: number }>()
  let touchStart: { distance: number; scale: number; x: number; y: number; tx: number; ty: number } | null = null
  const touchBaseline = () => {
    const points = [...touches.values()]
    touchStart = points.length ? { distance: points.length > 1 ? Math.hypot(points[1].x - points[0].x, points[1].y - points[0].y) : 0, scale, x: points[0].x, y: points[0].y, tx, ty } : null
  }
  content.addEventListener('pointerdown', raw => {
    const event = raw as PointerEvent
    if (target.kind === 'video' || event.pointerType === 'mouse') return
    if (!touches.size) { touchMoved = false; pinching = false } else pinching = true
    touches.set(event.pointerId, { x: event.clientX, y: event.clientY }); content.setPointerCapture(event.pointerId); touchBaseline()
  })
  content.addEventListener('pointermove', raw => {
    const event = raw as PointerEvent
    if (!touches.has(event.pointerId) || !touchStart) return
    if (Math.hypot(event.clientX - touchStart.x, event.clientY - touchStart.y) > 8) touchMoved = true
    event.preventDefault(); touches.set(event.pointerId, { x: event.clientX, y: event.clientY })
    const points = [...touches.values()]
    if (points.length > 1 && touchStart.distance > 0) scale = Math.min(MAX_SCALE, Math.max(MIN_SCALE, touchStart.scale * Math.hypot(points[1].x - points[0].x, points[1].y - points[0].y) / touchStart.distance))
    else { tx = touchStart.tx + points[0].x - touchStart.x; ty = touchStart.ty + points[0].y - touchStart.y }
    apply()
  })
  const endTouch = (raw: Event) => {
    const event = raw as PointerEvent
    if (!touches.has(event.pointerId)) return
    touches.delete(event.pointerId)
    if (!touches.size && !pinching && !touchMoved && event.type === 'pointerup') {
      const at = Date.now()
      if (lastTap && at - lastTap.at < 350 && Math.hypot(event.clientX - lastTap.x, event.clientY - lastTap.y) < 24) { if (scale === 1) zoomBy(2); else reset(); lastTap = null; ignoreDoubleClickUntil = at + 500 }
      else lastTap = { at, x: event.clientX, y: event.clientY }
    }
    touchBaseline()
  }
  content.addEventListener('pointerup', endTouch); content.addEventListener('pointercancel', endTouch)
  const onKey = (e: KeyboardEvent) => {
    if (e.key === 'Escape') {
      e.preventDefault()
      close()
    } else if (e.key === 'Tab') {
      const controls: HTMLElement[] = [...(content instanceof HTMLVideoElement ? [content] : []), ...bar.querySelectorAll('button')]
      const first = controls[0], last = controls.at(-1)
      if (e.shiftKey && (document.activeElement === first || document.activeElement === root)) { e.preventDefault(); last?.focus() }
      else if (!e.shiftKey && (document.activeElement === last || document.activeElement === root)) { e.preventDefault(); first?.focus() }
    } else if (target.kind === 'video') return
    else if (e.key === '+' || e.key === '=') zoomBy(ZOOM_STEP)
    else if (e.key === '-' || e.key === '_') zoomBy(1 / ZOOM_STEP)
    else if (e.key === '0') reset()
  }
  document.addEventListener('mousemove', onMove)
  document.addEventListener('mouseup', onUp)
  document.addEventListener('keydown', onKey)

  function close(): void {
    if (current?.root !== root) return
    document.removeEventListener('mousemove', onMove)
    document.removeEventListener('mouseup', onUp)
    document.removeEventListener('keydown', onKey)
    if (content instanceof HTMLVideoElement) { content.pause(); content.removeAttribute('src'); content.load() }
    root.remove()
    current = null
    target.onClose?.()
    previouslyFocused?.focus?.()
  }

  apply()
  document.body.appendChild(root)
  current = { root, close }
  root.focus()
  return root
}
