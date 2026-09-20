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
  // The 42px Obsidian ribbon (v1's compact AppSidebar), beside every screen.
  import { app } from '../lib/appState.svelte'
</script>

<nav class="knowledge-ribbon" aria-label="TwoZero" data-tauri-drag-region>
  {#each VIEW_TABS as tab (tab.id)}
    <button type="button" aria-label={tab.label} title={tab.label} aria-current={app.activeView === tab.id || (tab.id === 'notes' && app.activeView === 'files') ? 'page' : undefined} onclick={() => app.setActiveView(tab.id)} class="knowledge-icon {tab.id === 'settings' ? 'knowledge-ribbon-settings' : ''}"><tab.icon size={19} strokeWidth={1.6} /></button>
  {/each}
</nav>
