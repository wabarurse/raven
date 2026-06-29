import { useMutation, useQueryClient } from '@tanstack/react-query'
import { apiFetch } from '../apiFetch'
import { useEngineBaseUrl } from '../context'
import type { FileAsset } from '../types'

export const fileKeys = {
  all: ['files'] as const,
}

export function useUploadFile() {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (file: File) => {
      const form = new FormData()
      form.append('file', file)
      form.append('name', file.name)
      return apiFetch<FileAsset>(base, '/api/files', {
        method: 'POST',
        body: form,
      })
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: fileKeys.all }),
  })
}
