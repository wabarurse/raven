import { expect, test, vi } from 'vitest'
import { MAX_VIDEO_BYTES, readUpload } from './fileUpload'
test('rejects a video beyond the sync limit before allocating its bytes', async () => {
  const arrayBuffer = vi.fn()
  await expect(readUpload({ name: 'large.MOV', type: '', size: MAX_VIDEO_BYTES + 1, arrayBuffer } as unknown as File)).rejects.toThrow('64 mb')
  expect(arrayBuffer).not.toHaveBeenCalled()
})
