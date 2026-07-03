import { ErrorBoundary } from 'react-error-boundary'
import { Sidebar } from './components/Sidebar'
import { ScreenErrorFallback } from './components/ScreenErrorFallback'
import { NoteScreen } from './features/notes/NoteScreen'
import { HnoteScreen } from './features/hnotes/HnoteScreen'
import { TodoScreen } from './features/todos/TodoScreen'
import { EventScreen } from './features/events/EventScreen'
import { HabitScreen } from './features/habits/HabitScreen'
import { GraphScreen } from './features/graph/GraphScreen'
import { SettingsScreen } from './features/settings/SettingsScreen'
import { AppStateProvider, useAppState } from './lib/appState'
import { NotesEngineProvider } from '@notes-engine'
import { HnoteEngineProvider } from '@hnote-engine'

function Content() {
  const { activeView } = useAppState()
  if (activeView === 'notes') return <NoteScreen />
  if (activeView === 'hnotes') return <HnoteScreen />
  if (activeView === 'todos') return <TodoScreen />
  if (activeView === 'events') return <EventScreen />
  if (activeView === 'habits') return <HabitScreen />
  if (activeView === 'settings') return <SettingsScreen />
  return <GraphScreen />
}

export default function App() {
  const apiUrl = (import.meta.env.VITE_API_URL as string | undefined) ?? 'http://localhost:8080'
  return (
    <NotesEngineProvider baseUrl={apiUrl}>
    <HnoteEngineProvider baseUrl={apiUrl}>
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
    </HnoteEngineProvider>
    </NotesEngineProvider>
  )
}
