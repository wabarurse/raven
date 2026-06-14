import { ErrorBoundary } from 'react-error-boundary'
import { Sidebar } from './components/Sidebar'
import { ScreenErrorFallback } from './components/ScreenErrorFallback'
import { NoteScreen } from './features/notes/NoteScreen'
import { HnoteScreen } from './features/hnotes/HnoteScreen'
import { AppStateProvider, useAppState } from './lib/appState'

function Content() {
  const { activeView } = useAppState()
  return activeView === 'notes' ? <NoteScreen /> : <HnoteScreen />
}

export default function App() {
  return (
    <AppStateProvider>
      <div className="flex h-full overflow-hidden">
        {/* Sidebar has its own ErrorBoundary so a categories fetch failure
            shows inline and doesn't crash the whole app. */}
        <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
          <Sidebar />
        </ErrorBoundary>

        <main className="flex flex-1 overflow-hidden">
          <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
            <Content />
          </ErrorBoundary>
        </main>
      </div>
    </AppStateProvider>
  )
}
