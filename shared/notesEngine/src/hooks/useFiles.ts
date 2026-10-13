import { readUpload, type UploadInput } from '../fileUpload'
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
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


export function useFiles() {
  return useQuery({ networkMode: 'always', queryKey: fileKeys.all, queryFn: () => repo.listFiles() })
}

export function useUploadFile() {
  const qc = useQueryClient()
  return useMutation({
    networkMode: 'always',
    mutationFn: async (input: UploadInput): Promise<FileAsset> => {
      const { name, mime, bytes } = await readUpload(input)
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
