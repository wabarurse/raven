import { afterEach, expect, test, vi } from 'vitest'
import { EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'
import { fileEmbedExtension } from './fileEmbedExtension'
let view: EditorView | undefined
afterEach(() => { view?.destroy(); document.body.innerHTML = '' })
for (const action of ['paste', 'drop']) test(`${action} uploads video through the existing attachment callback`, async () => {
  const upload = vi.fn(async () => ({ name: 'clip.mp4', mimeType: 'video/mp4', url: '/api/files/clip/content' }))
  view = new EditorView({ parent: document.body, state: EditorState.create({ extensions: fileEmbedExtension({ upload }) }) })
  vi.spyOn(view, 'posAtCoords').mockReturnValue(0)
  const file = new File(['video'], 'clip.mp4', { type: 'video/mp4' })
  const event = new Event(action, { bubbles: true, cancelable: true })
  Object.defineProperty(event, action === 'paste' ? 'clipboardData' : 'dataTransfer', { value: { files: [file] } })
  view.contentDOM.dispatchEvent(event)
  await vi.waitFor(() => expect(view!.state.doc.toString()).toBe('![clip.mp4](/api/files/clip/content "video")\n'))
  expect(upload).toHaveBeenCalledWith(file)
  expect(event.defaultPrevented).toBe(true)
})
