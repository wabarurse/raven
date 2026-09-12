import React from 'react'
import ReactDOM from 'react-dom/client'
import { QueryClientProvider } from '@tanstack/react-query'
import { ErrorBoundary } from 'react-error-boundary'
import { Toaster } from 'sonner'
import { queryClient } from './lib/queryClient'
import { ScreenErrorFallback } from './components/ScreenErrorFallback'
import { bootstrapSync } from './lib/sync'
import App from './App'
import './styles/global.css'

const apiUrl = window.testApiBaseUrl ?? (import.meta.env.VITE_API_URL as string | undefined) ?? 'http://localhost:8080'

// Global renderer-process uncaught error handlers (Electron equivalent of RN's setJSExceptionHandler).
window.onerror = (message, source, lineno, colno, error) => {
  console.error('[renderer] uncaughtError', { message, source, lineno, colno, error })
}

window.addEventListener('unhandledrejection', (event) => {
  console.error('[renderer] unhandledRejection', event.reason)
})

function render(): void {
  ReactDOM.createRoot(document.getElementById('root') as HTMLElement).render(
    <React.StrictMode>
      <QueryClientProvider client={queryClient}>
        <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
          <App />
        </ErrorBoundary>
        <Toaster position="bottom-right" richColors />
      </QueryClientProvider>
    </React.StrictMode>,
  )
}

// Initialise the local-first engine (migrate the on-device DB) before the first
// render so hooks find a ready SQLite mirror. Render regardless on failure — the
// UI still works, sync just retries.
bootstrapSync(apiUrl).catch((err) => console.error('[renderer] sync bootstrap failed', err)).finally(render)
