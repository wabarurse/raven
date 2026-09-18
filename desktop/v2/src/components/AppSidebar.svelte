<script lang="ts" module>
  import { FileText, Network, PenLine, Settings } from '@lucide/svelte'
  import type { View } from '../lib/appState.svelte'

  export const VIEW_TABS: { id: View; label: string; icon: typeof FileText }[] = [
    { id: 'notes', label: 'Notes', icon: FileText },
    { id: 'hnotes', label: 'Handwritten', icon: PenLine },
    { id: 'graph', label: 'Graph', icon: Network },
    { id: 'settings', label: 'Settings', icon: Settings },
  ]
</script>

<script lang="ts">
  // v1's AppSidebar: the compact 42px ribbon beside Notes/Graph, and the
  // shadcn sidebar (collapsible to an icon rail, ⌘/Ctrl-B) elsewhere.
  import { PanelLeft } from '@lucide/svelte'
  import { app } from '../lib/appState.svelte'
  import SyncStatus from './SyncStatus.svelte'

  let { compact = false, open = true, ontoggle }: { compact?: boolean; open?: boolean; ontoggle?: () => void } = $props()

  const button = 'peer/menu-button flex w-full items-center gap-2 overflow-hidden rounded-md p-2 text-left text-sm outline-hidden ring-sidebar-ring transition-[width,height,padding] hover:bg-sidebar-accent hover:text-sidebar-accent-foreground focus-visible:ring-2 active:bg-sidebar-accent active:text-sidebar-accent-foreground data-[active=true]:bg-sidebar-accent data-[active=true]:font-medium data-[active=true]:text-sidebar-accent-foreground group-data-[collapsible=icon]:size-8! group-data-[collapsible=icon]:p-2! [&>span:last-child]:truncate [&>svg]:size-4 [&>svg]:shrink-0 h-8'
</script>

{#if compact}
  <nav class="knowledge-ribbon" aria-label="TwoZero" data-tauri-drag-region>
    {#each VIEW_TABS as tab (tab.id)}
      <button type="button" aria-label={tab.label} title={tab.label} aria-current={app.activeView === tab.id ? 'page' : undefined} onclick={() => app.setActiveView(tab.id)} class="knowledge-icon {tab.id === 'settings' ? 'knowledge-ribbon-settings' : ''}"><tab.icon size={19} strokeWidth={1.6} /></button>
    {/each}
  </nav>
{:else}
  <div class="group peer text-sidebar-foreground block" data-state={open ? 'expanded' : 'collapsed'} data-collapsible={open ? '' : 'icon'} data-variant="sidebar" data-side="left">
    <div class="relative w-(--sidebar-width) bg-transparent transition-[width] duration-200 ease-linear group-data-[collapsible=icon]:w-(--sidebar-width-icon)"></div>
    <div class="fixed inset-y-0 left-0 z-10 flex h-svh w-(--sidebar-width) border-r transition-[left,right,width] duration-200 ease-linear group-data-[collapsible=icon]:w-(--sidebar-width-icon)">
      <div class="bg-sidebar flex h-full w-full flex-col">
        <div class="flex flex-col gap-1 p-0">
          <!-- macOS traffic-light drag strip (keeps the toggle clear of the lights) -->
          <div class="h-7 shrink-0" data-tauri-drag-region></div>
          <div class="flex items-center px-2 pb-1 group-data-[collapsible=icon]:justify-center">
            <button type="button" class="inline-flex size-7 items-center justify-center rounded-md hover:bg-accent hover:text-accent-foreground [&_svg]:size-4" aria-label="Toggle Sidebar" onclick={ontoggle}><PanelLeft /></button>
          </div>
        </div>
        <div class="flex min-h-0 flex-1 flex-col gap-2 overflow-auto group-data-[collapsible=icon]:overflow-hidden">
          <nav aria-label="TwoZero" class="flex w-full min-w-0 flex-col gap-1 px-2">
            {#each VIEW_TABS as tab (tab.id)}
              <div class="group/menu-item relative">
                <button type="button" class={button} data-active={app.activeView === tab.id} aria-label={tab.label} aria-current={app.activeView === tab.id ? 'page' : undefined} title={open ? undefined : tab.label} onclick={() => app.setActiveView(tab.id)}><tab.icon /><span>{tab.label}</span></button>
              </div>
            {/each}
          </nav>
        </div>
        <!-- Subtle background-sync indicator (hidden in the collapsed icon rail) -->
        <div class="flex flex-col gap-2 p-0 group-data-[collapsible=icon]:hidden"><SyncStatus /></div>
      </div>
    </div>
  </div>
{/if}
