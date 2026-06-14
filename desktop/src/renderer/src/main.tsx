import React from 'react'
import ReactDOM from 'react-dom/client'
import { HashRouter } from 'react-router-dom'
import { QueryClientProvider } from '@tanstack/react-query'
import { ErrorBoundary } from 'react-error-boundary'
import { Toaster } from 'sonner'
import { queryClient } from './lib/queryClient'
import { ScreenErrorFallback } from './components/ScreenErrorFallback'
import App from './App'
import './styles/global.css'

// Global renderer-process uncaught error handlers (Electron equivalent of RN's setJSExceptionHandler).
window.onerror = (message, source, lineno, colno, error) => {
  console.error('[renderer] uncaughtError', { message, source, lineno, colno, error })
}

window.addEventListener('unhandledrejection', (event) => {
  console.error('[renderer] unhandledRejection', event.reason)
})

ReactDOM.createRoot(document.getElementById('root') as HTMLElement).render(
  <React.StrictMode>
    <QueryClientProvider client={queryClient}>
      <HashRouter>
        <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
          <App />
        </ErrorBoundary>
        <Toaster position="bottom-right" richColors />
      </HashRouter>
    </QueryClientProvider>
  </React.StrictMode>,
)
