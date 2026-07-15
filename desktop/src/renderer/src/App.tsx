import { ErrorBoundary } from 'react-error-boundary'
import { AppSidebar } from './components/AppSidebar'
import { SidebarInset, SidebarProvider } from './components/ui/sidebar'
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
      <SidebarProvider className="h-full min-h-0">
        <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
          <AppSidebar />
        </ErrorBoundary>

        <SidebarInset className="min-w-0 overflow-hidden">
          {/* Slim macOS window drag region (toggle now lives in the sidebar) */}
          <div
            className="h-7 shrink-0"
            style={{ WebkitAppRegion: 'drag' } as React.CSSProperties}
          />

          <div className="flex min-h-0 flex-1 overflow-hidden">
            <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
              <Content />
            </ErrorBoundary>
          </div>
        </SidebarInset>
      </SidebarProvider>
    </AppStateProvider>
    </HnoteEngineProvider>
    </NotesEngineProvider>
  )
}
