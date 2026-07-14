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

export function AppSidebar() {
  const { activeView, setActiveView } = useAppState()

  return (
    <Sidebar collapsible="icon">
      {/* macOS traffic-light drag region */}
      <SidebarHeader
        className="h-10 shrink-0"
        style={{ WebkitAppRegion: 'drag' } as React.CSSProperties}
      />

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
