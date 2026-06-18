import { ErrorBoundary } from 'react-error-boundary'
import { Sidebar } from './components/Sidebar'
import { ScreenErrorFallback } from './components/ScreenErrorFallback'
import { NoteScreen } from './features/notes/NoteScreen'
import { HnoteScreen } from './features/hnotes/HnoteScreen'
import { GraphScreen } from './features/graph/GraphScreen'
import { AppStateProvider, useAppState } from './lib/appState'

function Content() {
  const { activeView } = useAppState()
  if (activeView === 'notes') return <NoteScreen />
  if (activeView === 'hnotes') return <HnoteScreen />
  return <GraphScreen />
}

export default function App() {
  return (
    <AppStateProvider>
      <div className="flex h-full overflow-hidden">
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
