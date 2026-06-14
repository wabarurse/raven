import { QueryClient } from '@tanstack/react-query'
import { toast } from 'sonner'
import type { ApiError } from './api/types'

export const queryClient = new QueryClient({
  defaultOptions: {
    queries: {
      // throwOnError: true so query failures propagate to the nearest ErrorBoundary
      // instead of silently rendering empty UI.
      throwOnError: true,
      staleTime: 60_000,
      retry: 1,
    },
    mutations: {
      onError: (err) => {
        const apiErr = err as unknown as ApiError
        toast.error(apiErr.message ?? 'Something went wrong')
      },
    },
  },
})
