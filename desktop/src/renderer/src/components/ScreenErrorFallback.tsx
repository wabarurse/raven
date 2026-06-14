import type { FallbackProps } from 'react-error-boundary'

export function ScreenErrorFallback({ error, resetErrorBoundary }: FallbackProps) {
  const message =
    error && typeof error === 'object' && 'message' in error
      ? String(error.message)
      : 'An unexpected error occurred'

  return (
    <div className="flex h-full flex-col items-center justify-center gap-3 p-8 text-center">
      <p className="text-sm text-red-400">{message}</p>
      <button
        onClick={resetErrorBoundary}
        className="rounded-md bg-neutral-800 px-3 py-1.5 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors"
      >
        Try again
      </button>
    </div>
  )
}
