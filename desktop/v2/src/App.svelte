<script lang="ts">
  // Shell: title bar (drag region, view tabs, spotlight, sync) → the active
  // screen. Global keys: ⌥Space / ⌘K spotlight.
  import { FileText, Network, PenLine, Search, Settings } from '@lucide/svelte'
  import AttachmentScreen from './components/AttachmentScreen.svelte'
  import ErrorFallback from './components/ErrorFallback.svelte'
  import Spotlight from './components/Spotlight.svelte'
  import SyncStatus from './components/SyncStatus.svelte'
  import Toaster from './components/Toaster.svelte'
  import GraphScreen from './features/graph/GraphScreen.svelte'
  import HnoteScreen from './features/hnotes/HnoteScreen.svelte'
  import NoteScreen from './features/notes/NoteScreen.svelte'
  import SettingsScreen from './features/settings/SettingsScreen.svelte'
  import { app, type View } from './lib/appState.svelte'
  import { useDeepLinks } from './lib/deepLink.svelte'

  const TABS: { id: View; label: string; icon: typeof FileText }[] = [
    { id: 'notes', label: 'Notes', icon: FileText },
    { id: 'hnotes', label: 'Handwritten', icon: PenLine },
    { id: 'graph', label: 'Graph', icon: Network },
    { id: 'settings', label: 'Settings', icon: Settings },
  ]

  useDeepLinks()

  $effect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.defaultPrevented || e.isComposing) return
      const altSpace = e.altKey && (e.code === 'Space' || e.key === ' ')
      const cmdK = (e.metaKey || e.ctrlKey) && (e.key === 'k' || e.key === 'K')
      if (altSpace || cmdK) { e.preventDefault(); app.spotlightOpen = !app.spotlightOpen }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  })
</script>

<div class="app-shell">
  <header class="title-bar" data-tauri-drag-region>
    <nav class="tabs view-tabs" aria-label="TwoZero">
      {#each TABS as tab (tab.id)}
        <button type="button" aria-label={tab.label} title={tab.label.toLowerCase()} aria-current={app.activeView === tab.id ? 'page' : undefined} class:active={app.activeView === tab.id} onclick={() => app.setActiveView(tab.id)}>
          <tab.icon size={13} /><span>{tab.label.toLowerCase()}</span>
        </button>
      {/each}
    </nav>
    <div class="title-space" data-tauri-drag-region></div>
    <button type="button" class="text-button" aria-label="Open spotlight" title="search everything (⌘K)" onclick={() => (app.spotlightOpen = true)}><Search size={12} /><span>search</span><kbd>⌘K</kbd></button>
    <SyncStatus />
  </header>
  <main class="screen">
    <svelte:boundary>
      {#if app.activeView === 'files'}<AttachmentScreen />
      {:else if app.activeView === 'notes'}<NoteScreen />
      {:else if app.activeView === 'hnotes'}<HnoteScreen />
      {:else if app.activeView === 'settings'}<SettingsScreen />
      {:else}<GraphScreen />{/if}
      {#snippet failed(error, reset)}<ErrorFallback {error} {reset} />{/snippet}
    </svelte:boundary>
  </main>
</div>
{#if app.spotlightOpen}<Spotlight />{/if}
<Toaster />
