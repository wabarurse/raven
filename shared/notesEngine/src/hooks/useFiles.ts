import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { getReadUriBytes } from '../local/adapter'
import * as repo from '../local/repo'
import { kickPush } from '../sync/scheduler'
import type { FileAsset } from '../types'

/**
 * Local-first file hooks. Uploads write the bytes into the on-device blob cache
 * and insert a dirty row (returning a local URI, so an embed renders instantly
 * and offline); the background push uploads the bytes + metadata to the server.
 *
 * Accepts either a web File (desktop CodeMirror drop) or an RN picker result
 * ({ uri, name, type }) — the latter is read via the injected readUriBytes.
 */

export const fileKeys = {
  all: ['files'] as const,
}

type UploadInput = File | { uri: string; name: string; type?: string }

function inferredMime(name: string, mime?: string): string {
  if (mime) return mime
  const types: Record<string, string> = { pdf: 'application/pdf', png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp', svg: 'image/svg+xml', avif: 'image/avif' }
  return types[name.split('.').at(-1)?.toLocaleLowerCase() ?? ''] ?? 'application/octet-stream'
}

async function toBytes(input: UploadInput): Promise<{ name: string; mime: string; bytes: Uint8Array }> {
  if (typeof (input as File).arrayBuffer === 'function' && !(input as { uri?: string }).uri) {
    const file = input as File
    return { name: file.name, mime: inferredMime(file.name, file.type), bytes: new Uint8Array(await file.arrayBuffer()) }
  }
  const picked = input as { uri: string; name: string; type?: string }
  const read = getReadUriBytes()
  if (!read) throw new Error('readUriBytes not configured for this platform')
  return { name: picked.name, mime: inferredMime(picked.name, picked.type), bytes: await read(picked.uri) }
}

export function useFiles() {
  return useQuery({ networkMode: 'always', queryKey: fileKeys.all, queryFn: () => repo.listFiles() })
}

export function useUploadFile() {
  const qc = useQueryClient()
  return useMutation({
    networkMode: 'always',
    mutationFn: async (input: UploadInput): Promise<FileAsset> => {
      const { name, mime, bytes } = await toBytes(input)
      return repo.createFileFromBytes(name, mime, bytes)
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: fileKeys.all })
      kickPush()
    },
  })
}

export function useDeleteFile() {
  const qc = useQueryClient()
  return useMutation({
    networkMode: 'always',
    mutationFn: (id: string) => repo.deleteFile(id),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: fileKeys.all })
      kickPush()
    },
  })
}

export function useRenameFile() {
  const qc = useQueryClient()
  return useMutation({
    networkMode: 'always',
    mutationFn: ({ id, name }: { id: string; name: string }) => repo.renameFile(id, name),
    onSuccess: () => { qc.invalidateQueries({ queryKey: fileKeys.all }); kickPush() },
  })
}
