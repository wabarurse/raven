import {
  FileText,
  PenLine,
  ListTodo,
  Calendar,
  Activity,
  Network,
  Settings,
  type LucideIcon,
} from 'lucide-react'
import { useAppState, type View } from '../lib/appState'
import { SyncStatusPill } from './SyncStatusPill'
import {
  Sidebar,
  SidebarContent,
  SidebarFooter,
  SidebarHeader,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
  SidebarTrigger,
} from './ui/sidebar'

const VIEW_TABS: { id: View; label: string; icon: LucideIcon }[] = [
  { id: 'notes', label: 'Notes', icon: FileText },
  { id: 'hnotes', label: 'Handwritten', icon: PenLine },
  { id: 'todos', label: 'Todos', icon: ListTodo },
  { id: 'events', label: 'Events', icon: Calendar },
  { id: 'habits', label: 'Habits', icon: Activity },
  { id: 'graph', label: 'Graph', icon: Network },
  { id: 'settings', label: 'Settings', icon: Settings },
]

export function AppSidebar({ compact = false }: { compact?: boolean }) {
  const { activeView, setActiveView } = useAppState()

  if (compact) return <nav className="knowledge-ribbon" aria-label="TwoZero">
    {VIEW_TABS.map(tab => <button key={tab.id} aria-label={tab.label} title={tab.label} aria-current={activeView === tab.id ? 'page' : undefined} onClick={() => setActiveView(tab.id)} className={'knowledge-icon ' + (tab.id === 'settings' ? 'knowledge-ribbon-settings' : '')}><tab.icon size={19} strokeWidth={1.6} /></button>)}
  </nav>

  return (
    <Sidebar collapsible="icon">
      <SidebarHeader className="gap-1 p-0">
        {/* macOS traffic-light drag strip (keeps the toggle clear of the lights) */}
        <div
          className="h-7 shrink-0"
          style={{ WebkitAppRegion: 'drag' } as React.CSSProperties}
        />
        {/* Primary sidebar toggle — top of the sidebar */}
        <div
          className="flex items-center px-2 pb-1 group-data-[collapsible=icon]:justify-center"
          style={{ WebkitAppRegion: 'no-drag' } as React.CSSProperties}
        >
          <SidebarTrigger />
        </div>
      </SidebarHeader>

      <SidebarContent>
        <SidebarMenu className="px-2">
          {VIEW_TABS.map((tab) => (
            <SidebarMenuItem key={tab.id}>
              <SidebarMenuButton
                isActive={activeView === tab.id}
                onClick={() => setActiveView(tab.id)}
                tooltip={tab.label}
              >
                <tab.icon />
                <span>{tab.label}</span>
              </SidebarMenuButton>
            </SidebarMenuItem>
          ))}
        </SidebarMenu>
      </SidebarContent>

      {/* Subtle background-sync indicator (hidden in the collapsed icon rail) */}
      <SidebarFooter className="group-data-[collapsible=icon]:hidden p-0">
        <SyncStatusPill />
      </SidebarFooter>
    </Sidebar>
  )
}
