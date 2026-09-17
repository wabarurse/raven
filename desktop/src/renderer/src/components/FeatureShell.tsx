import type { ReactNode } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { ScreenErrorFallback } from './ScreenErrorFallback'
import {
  Sidebar,
  SidebarContent,
  SidebarHeader,
  SidebarInset,
  SidebarProvider,
  SidebarTrigger,
  useSidebar,
} from './ui/sidebar'

type Props = {
  /** The per-feature list column (NotesList, HnotesList, …). */
  list: ReactNode
  /** The detail / editor pane. */
  children: ReactNode
}

function FeatureShellInner({ list, children }: Props) {
  const { open } = useSidebar()

  return (
    <>
      <Sidebar side="left" collapsible="offcanvas" className="absolute h-full">
        {/* List toggle — top of the list sidebar */}
        <SidebarHeader className="h-9 flex-row items-center border-b border-neutral-800 p-0 px-2">
          <SidebarTrigger />
        </SidebarHeader>
        <SidebarContent className="p-0">
          <ErrorBoundary FallbackComponent={ScreenErrorFallback}>{list}</ErrorBoundary>
        </SidebarContent>
      </Sidebar>

      <SidebarInset className="min-w-0 overflow-hidden">
        {/* Small reopen affordance in the pane while the list is hidden */}
        {!open && (
          <SidebarTrigger className="absolute left-2 top-2 z-20 bg-background/80 backdrop-blur" />
        )}
        <div className="flex min-h-0 flex-1 flex-col overflow-hidden">{children}</div>
      </SidebarInset>
    </>
  )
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
      <FeatureShellInner list={list}>{children}</FeatureShellInner>
    </SidebarProvider>
  )
}
