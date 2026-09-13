import { useEffect } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { AppSidebar } from './components/AppSidebar'
import { Spotlight } from './components/Spotlight'
import { SidebarInset, SidebarProvider } from './components/ui/sidebar'
import { ScreenErrorFallback } from './components/ScreenErrorFallback'
import { AttachmentScreen } from './components/attachments/AttachmentScreen'
import { NoteScreen } from './features/notes/NoteScreen'
import { HnoteScreen } from './features/hnotes/HnoteScreen'
import { TodoScreen } from './features/todos/TodoScreen'
import { EventScreen } from './features/events/EventScreen'
import { HabitScreen } from './features/habits/HabitScreen'
import { GraphScreen } from './features/graph/GraphScreen'
import { SettingsScreen } from './features/settings/SettingsScreen'
import { AppStateProvider, useAppState } from './lib/appState'
import { useDeepLinks } from './lib/deepLink'
import { NotesEngineProvider } from '@notes-engine'
import { HnoteEngineProvider } from '@hnote-engine'
import './components/notes/workspace.css'

// Global spotlight hotkey: Option/Alt+Space, plus Cmd/Ctrl+K as a familiar
// command-palette fallback. Rendered inside the provider so it can toggle state.
function SpotlightLayer() {
  const { spotlightOpen, setSpotlightOpen } = useAppState()

  useEffect(() => {
    function onKeyDown(e: KeyboardEvent) {
      if (e.defaultPrevented || e.isComposing) return
      const altSpace = e.altKey && (e.code === 'Space' || e.key === ' ')
      const cmdK = (e.metaKey || e.ctrlKey) && (e.key === 'k' || e.key === 'K')
      if (altSpace || cmdK) {
        e.preventDefault()
        setSpotlightOpen(!spotlightOpen)
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [spotlightOpen, setSpotlightOpen])

  return spotlightOpen ? <Spotlight /> : null
}

// WAB-179: `twozero://connected/google` (the OAuth callback redirecting back to
// the app) lands on Settings with a fresh connections list.
function DeepLinkLayer() {
  useDeepLinks()
  return null
}

function Content() {
  const { activeView } = useAppState()
  if (activeView === 'files') return <AttachmentScreen />
  if (activeView === 'notes') return <NoteScreen />
  if (activeView === 'hnotes') return <HnoteScreen />
  if (activeView === 'todos') return <TodoScreen />
  if (activeView === 'events') return <EventScreen />
  if (activeView === 'habits') return <HabitScreen />
  if (activeView === 'settings') return <SettingsScreen />
  return <GraphScreen />
}

function AppFrame() {
  const { activeView } = useAppState()
  if (activeView === 'notes' || activeView === 'files' || activeView === 'graph') return <div className="knowledge-app">
    <div className="knowledge-window-drag" />
    <AppSidebar compact />
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}><Content /></ErrorBoundary>
  </div>
  return <>
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}><AppSidebar /></ErrorBoundary>
    <SidebarInset className="min-w-0 overflow-hidden">
      <div className="h-7 shrink-0" style={{ WebkitAppRegion: 'drag' } as React.CSSProperties} />
      <div className="flex min-h-0 flex-1 overflow-hidden"><ErrorBoundary FallbackComponent={ScreenErrorFallback}><Content /></ErrorBoundary></div>
    </SidebarInset>
  </>
}

export default function App() {
  const apiUrl = window.testApiBaseUrl ?? (import.meta.env.VITE_API_URL as string | undefined) ?? 'http://localhost:8080'
  return (
    <NotesEngineProvider baseUrl={apiUrl}>
    <HnoteEngineProvider baseUrl={apiUrl}>
    <AppStateProvider>
      <SidebarProvider className="h-full min-h-0">
        <AppFrame />
        <SpotlightLayer />
        <DeepLinkLayer />
      </SidebarProvider>
    </AppStateProvider>
    </HnoteEngineProvider>
    </NotesEngineProvider>
  )
}
