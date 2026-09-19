import { describe, expect, it } from 'vitest'
import { blobLocalUri } from './tauriBridge'
import { sanitizeFileName } from '@ui/lib/exportNotePdf'

describe('blobLocalUri', () => {
  it('matches the Rust scheme handler: encoded segments under twozero-blob://local', () => {
    expect(blobLocalUri('files/a b/original.png', false)).toBe('twozero-blob://local/files/a%20b/original.png')
  })
  it('uses the WebView2 mapping on Windows', () => {
    expect(blobLocalUri('files/x/thumbnail.png', true)).toBe('http://twozero-blob.localhost/files/x/thumbnail.png')
  })
})

describe('sanitizeFileName (same rule as v1)', () => {
  it('drops path and reserved characters, collapses space, caps length', () => {
    expect(sanitizeFileName('Projects/Plan: Q3?')).toBe('ProjectsPlan Q3')
    expect(sanitizeFileName('  ')).toBe('note')
    expect(sanitizeFileName('x'.repeat(100))).toHaveLength(80)
  })
})
