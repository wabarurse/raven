import type { ReactNode } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { ScreenErrorFallback } from './ScreenErrorFallback'
import {
  Sidebar,
  SidebarContent,
  SidebarInset,
  SidebarProvider,
  SidebarTrigger,
} from './ui/sidebar'

type Props = {
  /** The per-feature list column (NotesList, TodosList, …). */
  list: ReactNode
  /** The detail / editor pane. */
  children: ReactNode
}

/**
 * Wraps a feature screen's list + detail panes in an independently-toggleable
 * secondary sidebar (offcanvas). Uses its OWN SidebarProvider — separate cookie
 * (`list_state`) and keyboard shortcut (⌘/Ctrl-J) from the primary nav (⌘/Ctrl-B).
 *
 * The provider wrapper is a CSS containing block (`transform: translateZ(0)`) so
 * shadcn's `position: fixed` sidebar panel anchors to THIS feature region rather
 * than the viewport (which would otherwise overlap the primary rail).
 */
export function FeatureShell({ list, children }: Props) {
  return (
    <SidebarProvider
      keyboardShortcut="j"
      cookieName="list_state"
      className="relative h-full min-h-0 overflow-hidden"
      style={
        {
          transform: 'translateZ(0)',
          '--sidebar-width': 'var(--list-width)',
        } as React.CSSProperties
      }
    >
      <Sidebar side="left" collapsible="offcanvas" className="absolute h-full">
        <SidebarContent className="p-0">
          <ErrorBoundary FallbackComponent={ScreenErrorFallback}>{list}</ErrorBoundary>
        </SidebarContent>
      </Sidebar>

      <SidebarInset className="min-w-0 overflow-hidden">
        <header className="flex h-9 shrink-0 items-center border-b border-neutral-800 px-2">
          <SidebarTrigger />
        </header>
        <div className="flex min-h-0 flex-1 flex-col overflow-hidden">{children}</div>
      </SidebarInset>
    </SidebarProvider>
  )
}
