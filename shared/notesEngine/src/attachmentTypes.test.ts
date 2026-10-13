import { expect, test } from 'vitest'
import { attachmentKind, inferredMime } from './attachmentTypes'
import { attachmentMarkdown, attachmentTarget } from './attachments'
import { isEmbeddable } from './fileEmbedExtension'

test('recognizes camera and web videos even when the picker omits their MIME type', () => {
  for (const [name, type] of [['clip.MOV', 'video/quicktime'], ['clip.mp4', 'video/mp4'], ['clip.webm', 'video/webm'], ['clip.m4v', 'video/mp4'], ['clip.ogv', 'video/ogg']]) {
    expect(inferredMime(name, '')).toBe(type)
    expect(inferredMime(name, 'application/octet-stream')).toBe(type)
    expect(isEmbeddable({ name, type: '' })).toBe(true)
    expect(attachmentKind(type, 'Renamed clip')).toBe('video')
  }
  expect(isEmbeddable({ name: 'data.zip', type: 'application/zip' })).toBe(false)
})
test('a video keeps a stable type marker after a rename without an extension', () => {
  const file = { name: 'Renamed clip', mimeType: 'video/mp4', url: 'https://site/api/files/abc/content' }
  expect(attachmentTarget(file).kind).toBe('video')
  expect(attachmentMarkdown(file)).toBe('![Renamed clip](https://site/api/files/abc/content "video")')
})
