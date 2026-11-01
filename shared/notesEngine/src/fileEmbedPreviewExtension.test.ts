// WAB-192 — images (and PDFs) in notes behave like Obsidian: text-width by
// default, a drag-resize is written back into the markdown as `|width`, the
// widget stays rendered while the cursor is on its line, and clicking an image
// opens a zoomable preview instead of collapsing to the raw link. Drives a real
// CodeMirror EditorView in jsdom; layout-dependent bits are stubbed per element.
import { afterEach, describe, expect, it, vi } from 'vitest'
import { EditorSelection, EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'
import { markdown, markdownLanguage } from '@codemirror/lang-markdown'
import { fileEmbedPreviewExtension } from './fileEmbedPreviewExtension'

const views: EditorView[] = []
afterEach(() => {
  while (views.length) views.pop()!.destroy()
  document.body.innerHTML = ''
})

function mount(doc: string, cursor = 0): EditorView {
  const parent = document.createElement('div')
  document.body.appendChild(parent)
  const view = new EditorView({
    parent,
    state: EditorState.create({
      doc,
      selection: EditorSelection.cursor(cursor),
      extensions: [markdown({ base: markdownLanguage }), fileEmbedPreviewExtension('http://localhost:8080')],
    }),
  })
  views.push(view)
  return view
}

const IMG = 'http://x/cat.png'
const embed = (view: EditorView) => view.contentDOM.querySelector<HTMLElement>('.cm-file-embed')
const image = (view: EditorView) => view.contentDOM.querySelector<HTMLImageElement>('.cm-file-embed-img')
const lightbox = () => document.body.querySelector<HTMLElement>('.cm-embed-lightbox')

function mouse(target: EventTarget, type: string, init: MouseEventInit = {}): void {
  target.dispatchEvent(new MouseEvent(type, { bubbles: true, cancelable: true, ...init }))
}

/** jsdom has no layout: give the wrapper a measurable width for a drag. */
function fakeWidth(el: HTMLElement, width: number, height = 100): void {
  el.getBoundingClientRect = () =>
    ({ x: 0, y: 0, top: 0, left: 0, right: width, bottom: height, width, height, toJSON: () => ({}) }) as DOMRect
}

function drag(handle: Element, dx: number, dy = 0): void {
  mouse(handle, 'pointerdown', { clientX: 500, clientY: 500, button: 0 })
  mouse(document, 'pointermove', { clientX: 500 + dx, clientY: 500 + dy })
  mouse(document, 'pointerup', { clientX: 500 + dx, clientY: 500 + dy })
}

describe('image embeds (WAB-192)', () => {
  it('renders a freshly attached image at the full text width', () => {
    const view = mount(`intro\n![cat](${IMG})\n`)
    const wrapper = embed(view)!
    expect(wrapper.dataset.embedKind).toBe('image')
    expect(wrapper.style.width).toBe('100%')
    expect(image(view)!.style.width).toBe('100%')
    expect(image(view)!.style.height).toBe('auto')
  })

  it('applies an Obsidian-style |width suffix and hides it from the caption', () => {
    const view = mount(`intro\n![cat|320](${IMG})\n`)
    const wrapper = embed(view)!
    expect(wrapper.style.width).toBe('320px')
    expect(wrapper.style.maxWidth).toBe('100%')
    expect(image(view)!.alt).toBe('cat')
    expect(wrapper.querySelector('.cm-file-embed-caption')!.textContent).toBe('cat')
  })

  it('applies a |WxH suffix to both dimensions', () => {
    const view = mount(`intro\n![cat|320x240](${IMG})\n`)
    expect(embed(view)!.style.width).toBe('320px')
    expect(image(view)!.style.height).toBe('240px')
  })

  it('keeps the image rendered (source shown alongside) while the cursor is on its line', () => {
    const doc = `intro\n![cat|320](${IMG})\n`
    const view = mount(doc, doc.indexOf('![') + 2)
    expect(embed(view)).not.toBeNull()
    expect(embed(view)!.style.width).toBe('320px')
    expect(view.contentDOM.textContent).toContain('![cat|320]')
  })

  it('persists a drag-resize into the markdown as |width', () => {
    const doc = `intro\n![cat](${IMG})\n`
    const view = mount(doc)
    const wrapper = embed(view)!
    fakeWidth(wrapper, 400)
    drag(wrapper.querySelector('.cm-file-embed-resize')!, -150)
    expect(view.state.doc.toString()).toBe(`intro\n![cat|250](${IMG})\n`)
    // The rebuilt widget carries the persisted size; nothing else moved.
    expect(embed(view)!.style.width).toBe('250px')
    expect(view.state.selection.main.head).toBe(0)
  })

  it('never shrinks below the minimum width', () => {
    const view = mount(`intro\n![cat](${IMG})\n`)
    const wrapper = embed(view)!
    fakeWidth(wrapper, 400)
    drag(wrapper.querySelector('.cm-file-embed-resize')!, -1000)
    expect(view.state.doc.toString()).toBe(`intro\n![cat|80](${IMG})\n`)
  })

  it('clicking the image opens a zoomable preview and does not reveal the source', () => {
    const doc = `intro\n![cat|320](${IMG})\n`
    const view = mount(doc)
    const img = image(view)!
    mouse(img, 'mousedown', { button: 0 })
    mouse(img, 'click', { button: 0 })

    const box = lightbox()!
    expect(box).not.toBeNull()
    expect(box.getAttribute('role')).toBe('dialog')
    const preview = box.querySelector<HTMLImageElement>('.cm-embed-lightbox-img')!
    expect(preview.src).toBe(IMG)
    expect(preview.style.transform).toContain('scale(1)')

    // The editor selection stayed put, so the raw markdown is still hidden.
    expect(view.state.selection.main.head).toBe(0)
    expect(view.contentDOM.textContent).not.toContain('![cat')
    expect(embed(view)).not.toBeNull()

    // Zoom in with the wheel (one notch is a gentle ~10%, WAB-198) and the
    // buttons, reset, then close with Escape.
    box.dispatchEvent(new WheelEvent('wheel', { deltaY: -100, bubbles: true, cancelable: true }))
    expect(preview.style.transform).toContain('scale(1.1052)')
    ;(box.querySelector('.cm-embed-lightbox-zoom-in') as HTMLElement).click()
    expect(preview.style.transform).toContain('scale(1.3815)')
    ;(box.querySelector('.cm-embed-lightbox-zoom-out') as HTMLElement).click()
    expect(preview.style.transform).toContain('scale(1.1052)')
    ;(box.querySelector('.cm-embed-lightbox-zoom-reset') as HTMLElement).click()
    expect(preview.style.transform).toContain('scale(1)')
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
    expect(lightbox()).toBeNull()
  })

  it('closes the preview from its close button and by clicking the backdrop', () => {
    const view = mount(`intro\n![cat](${IMG})\n`)
    image(view)!.click()
    ;(lightbox()!.querySelector('.cm-embed-lightbox-close') as HTMLElement).click()
    expect(lightbox()).toBeNull()
    image(view)!.click()
    lightbox()!.click()
    expect(lightbox()).toBeNull()
  })
})

describe('an embed alone on its line collapses the line onto itself', () => {
  const lines = (view: EditorView) => [...view.contentDOM.querySelectorAll('.cm-line')].map((line) => line.textContent)

  it('replaces the whole line with a block widget: no leftover line box or widget buffer', () => {
    const view = mount(`intro\n![cat](${IMG})\noutro`)
    const wrapper = embed(view)!
    // The embed is a direct block of the content, not a widget inside a (now empty) text line.
    expect(wrapper.closest('.cm-line')).toBeNull()
    expect(wrapper.closest('.cm-file-embed-block')!.parentElement).toBe(view.contentDOM)
    expect(view.contentDOM.querySelector('.cm-widgetBuffer')).toBeNull()
    expect(lines(view)).toEqual(['intro', 'outro'])
    expect(view.contentDOM.textContent).not.toContain('![cat')
    // Spacing is padding on the block (CodeMirror cannot measure margins), not margin on the embed.
    expect(parseFloat(wrapper.style.marginTop)).toBe(0)
    expect(wrapper.parentElement!.style.paddingTop).toBe('4px')
  })

  it('collapses the same way for a PDF and for a video', () => {
    const pdf = mount(`intro\n![📄 report.pdf](http://x/t.png "open:http://x/report.pdf")\noutro`)
    expect(embed(pdf)!.dataset.embedKind).toBe('pdf')
    expect(embed(pdf)!.closest('.cm-line')).toBeNull()
    expect(lines(pdf)).toEqual(['intro', 'outro'])
    const pause = vi.spyOn(HTMLMediaElement.prototype, 'pause').mockImplementation(() => {})
    const load = vi.spyOn(HTMLMediaElement.prototype, 'load').mockImplementation(() => {})
    try {
      const video = mount('intro\n![clip](/api/files/clip/content "video")\noutro')
      expect(embed(video)!.dataset.embedKind).toBe('video')
      expect(embed(video)!.closest('.cm-line')).toBeNull()
      expect(lines(video)).toEqual(['intro', 'outro'])
    } finally { pause.mockRestore(); load.mockRestore() }
  })

  it('collapses in a read-only view even with the cursor on the line', () => {
    const doc = `intro\n![cat](${IMG})\noutro`
    const parent = document.createElement('div')
    document.body.appendChild(parent)
    const view = new EditorView({
      parent,
      state: EditorState.create({
        doc,
        selection: EditorSelection.cursor(doc.indexOf('![') + 2),
        extensions: [markdown({ base: markdownLanguage }), EditorState.readOnly.of(true), fileEmbedPreviewExtension('http://localhost:8080')],
      }),
    })
    views.push(view)
    expect(embed(view)!.closest('.cm-line')).toBeNull()
    expect(lines(view)).toEqual(['intro', 'outro'])
  })

  it('brings the source back (embed still shown below) when the cursor enters the line, and collapses again on leaving', () => {
    const doc = `intro\n![cat](${IMG})\noutro`
    const view = mount(doc)
    view.dispatch({ selection: { anchor: doc.indexOf('![') + 2 } })
    expect(lines(view)).toEqual(['intro', `![cat](${IMG})`, 'outro'])
    expect(embed(view)).not.toBeNull()
    view.dispatch({ selection: { anchor: 0 } })
    expect(lines(view)).toEqual(['intro', 'outro'])
    expect(embed(view)!.closest('.cm-line')).toBeNull()
  })

  it('keeps an embed that shares its line with text inline, so no text is swallowed', () => {
    const view = mount(`see ![cat](${IMG}) here\nnext`)
    const wrapper = embed(view)!
    expect(wrapper.closest('.cm-line')).not.toBeNull()
    expect(view.contentDOM.querySelector('.cm-file-embed-block')).toBeNull()
    expect(lines(view)[0]).toContain('see')
    expect(lines(view)[0]).toContain('here')
  })

  it('keeps an embed whose alt text spans two lines inline, so the second line is not left behind', () => {
    const view = mount(`intro\n![cat\nfood](${IMG})\nnext`)
    expect(view.contentDOM.querySelector('.cm-file-embed-block')).toBeNull()
    expect(lines(view).join('|')).not.toContain('food')
  })

  it('keeps two embeds on one line inline', () => {
    const view = mount(`![a](${IMG}) ![b](${IMG})\nnext`)
    expect(view.contentDOM.querySelectorAll('.cm-file-embed')).toHaveLength(2)
    expect(view.contentDOM.querySelector('.cm-file-embed-block')).toBeNull()
  })
})

describe('PDF embeds (WAB-192)', () => {
  const PDF = `![📄 report.pdf|500x300](http://x/t.png "open:http://x/report.pdf")`

  it('renders at the full text width by default and honours |WxH', () => {
    const plain = mount(`intro\n![📄 report.pdf](http://x/t.png "open:http://x/report.pdf")\n`)
    expect(embed(plain)!.dataset.embedKind).toBe('pdf')
    expect(embed(plain)!.style.width).toBe('100%')

    const sized = mount(`intro\n${PDF}\n`)
    const wrapper = embed(sized)!
    expect(wrapper.style.width).toBe('500px')
    expect(wrapper.querySelector<HTMLIFrameElement>('.cm-file-embed-frame')!.style.height).toBe('300px')
    expect(wrapper.querySelector('.cm-file-embed-caption')!.textContent).toBe('📄 report.pdf')
  })

  it('persists a drag-resize as |WxH', () => {
    const view = mount(`intro\n${PDF}\n`)
    const wrapper = embed(view)!
    fakeWidth(wrapper, 500, 300)
    drag(wrapper.querySelector('.cm-file-embed-resize')!, 100, -50)
    expect(view.state.doc.toString()).toBe(
      `intro\n![📄 report.pdf|600x250](http://x/t.png "open:http://x/report.pdf")\n`,
    )
  })

  it('stays rendered while the cursor is on its line and opens the same preview', () => {
    const doc = `intro\n${PDF}\n`
    const view = mount(doc, doc.indexOf('![') + 2)
    expect(embed(view)).not.toBeNull()
    expect(view.contentDOM.textContent).toContain('![📄 report.pdf|500x300]')
    ;(embed(view)!.querySelector('.cm-file-embed-open') as HTMLElement).click()
    const box = lightbox()!
    expect(box.getAttribute('role')).toBe('dialog')
    expect(box.querySelector<HTMLIFrameElement>('.cm-embed-lightbox-frame')!.src).toBe('http://x/report.pdf')
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
    expect(lightbox()).toBeNull()
  })
})

describe('video embeds', () => {
  it('shares the image width/resize rules and keeps a video type despite a renamed PDF-looking label', () => {
    // jsdom has no decoder; browser specs exercise actual playback.
    const pause = vi.spyOn(HTMLMediaElement.prototype, 'pause').mockImplementation(() => {})
    const load = vi.spyOn(HTMLMediaElement.prototype, 'load').mockImplementation(() => {})
    try {
      const view = mount('intro\n![Holiday.pdf|320](/api/files/clip/content "video")\n')
      const wrapper = embed(view)!
      expect(wrapper.dataset.embedKind).toBe('video')
      expect(wrapper.style.width).toBe('320px')
      expect(wrapper.querySelector('video')?.controls).toBe(true)
      fakeWidth(wrapper, 320, 180)
      drag(wrapper.querySelector('.cm-file-embed-resize')!, -80)
      expect(view.state.doc.toString()).toContain('![Holiday.pdf|240](/api/files/clip/content "video")')
      view.destroy(); views.splice(views.indexOf(view), 1)
    } finally { pause.mockRestore(); load.mockRestore() }
  })
})
