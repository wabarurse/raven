import { QueryClient } from '@tanstack/react-query'
import Toast from 'react-native-toast-message'
import type { ApiError } from './api/types'

export const queryClient = new QueryClient({
  defaultOptions: {
    queries: {
      throwOnError: true,
      staleTime: 60_000,
      retry: 1,
    },
    mutations: {
      onError: (err) => {
        const apiErr = err as unknown as ApiError
        Toast.show({
          type: 'error',
          text1: apiErr.message ?? 'Something went wrong',
        })
      },
    },
  },
})
