// @vitest-environment node
import { DatabaseSync } from 'node:sqlite'
import { beforeEach, afterEach, expect, test, vi } from 'vitest'
import { configureSync, type BlobStore, type SqlAdapter } from './local/adapter'
import { migrate } from './local/schema'
import { createFileFromBytes, renameFile } from './local/repo'
import { attachmentBytes, attachmentId, attachmentLink, attachmentLocalFile, attachmentMarkdown, attachmentPosition, attachmentTarget } from './attachments'

let db: DatabaseSync, sql: SqlAdapter, blobs: BlobStore
const cache = new Map<string, Uint8Array>()
beforeEach(async () => {
  cache.clear(); db = new DatabaseSync(':memory:')
  sql = { all: async (s, p = []) => db.prepare(s).all(...p) as never, get: async (s, p = []) => db.prepare(s).get(...p) as never, run: async (s, p = []) => { db.prepare(s).run(...p) }, execScript: async s => db.exec(s), batch: async ops => { for (const op of ops) db.prepare(op.sql).run(...(op.params ?? [])) } }
  blobs = { has: async rel => cache.has(rel), writeBytes: async (rel, bytes) => { cache.set(rel, bytes) }, readBytes: async rel => cache.get(rel) ?? null, localUri: rel => 'cache://' + rel, remove: async rel => { cache.delete(rel) }, downloadFromUrl: vi.fn(async () => { throw new Error('offline') }), uploadTo: async () => {} }
  configureSync({ sql, blobs, baseUrl: 'https://local.test', randomUUID: () => crypto.randomUUID() }); await migrate(sql)
})
afterEach(() => { db.close(); vi.restoreAllMocks() })

test('an imported original renders immediately offline, and renaming preserves its bytes and stable links', async () => {
  const bytes = new Uint8Array([1, 2, 3]), file = await createFileFromBytes('first.pdf', 'application/pdf', bytes)
  const target = attachmentTarget(file)
  const link = attachmentLink(target, { page: 2, selection: [4, 12], text: 'a | quote' })
  expect(attachmentPosition(link.split('|')[0])).toMatchObject({ page: 2, selection: [4, 12], text: 'a | quote' })
  expect((await attachmentBytes(target)).bytes).toEqual(bytes)
  await renameFile(file.id, 'renamed without extension')
  expect(await attachmentBytes({ ...target, label: 'renamed without extension' })).toEqual({ bytes, mime: 'application/pdf', name: 'renamed without extension' })
  expect((await attachmentLocalFile(target)).rel).toBe(`files/${file.id}/original.pdf`)
  expect(blobs.downloadFromUrl).not.toHaveBeenCalled()
})

test('a missing cached download is retryable and concurrent readers download only once', async () => {
  const file = await createFileFromBytes('photo.png', 'image/png', new Uint8Array([7])), target = attachmentTarget(file)
  cache.clear()
  await expect(attachmentBytes(target)).rejects.toThrow('offline')
  const download = vi.spyOn(blobs, 'downloadFromUrl').mockImplementation(async (_url, rel) => { await new Promise(resolve => setTimeout(resolve, 5)); cache.set(rel, new Uint8Array([8])) })
  download.mockClear() // spyOn reuses the vi.fn above, which already counted the offline attempt
  const results = await Promise.all([attachmentBytes(target), attachmentBytes(target)])
  expect(results.map(result => [...result.bytes])).toEqual([[8], [8]])
  expect(download).toHaveBeenCalledTimes(1) // both concurrent readers share this retry
  expect(await sql.get('SELECT storage_cached FROM files WHERE id = ?', [file.id])).toEqual({ storage_cached: 1 })
})

test('stable references preserve page destinations and reject invalid page/selection ranges', () => {
  expect(attachmentId('file:abc#page=2')).toBe('abc')
  expect(attachmentId('https://site/api/files/abc/content#page=2')).toBe('abc')
  expect(attachmentPosition('#page=-2&selection=8,2')).toEqual({ page: 1 })
  expect(attachmentMarkdown({ name: 'Report [draft].pdf', mimeType: 'application/pdf', url: 'https://site/api/files/abc/content' })).toContain('open:https://site/api/files/abc/content')
})

test('video originals reuse the offline cache after a rename', async () => {
  const bytes = new Uint8Array([0, 0, 0, 32]), file = await createFileFromBytes('clip.mov', 'video/quicktime', bytes)
  const renamed = await renameFile(file.id, 'Holiday')
  const target = attachmentTarget(renamed)
  expect(target.kind).toBe('video')
  expect(await attachmentBytes(target)).toEqual({ bytes, mime: 'video/quicktime', name: 'Holiday' })
  expect((await attachmentLocalFile(target)).rel).toBe(`files/${file.id}/original.mov`)
  expect(blobs.downloadFromUrl).not.toHaveBeenCalled()
})
