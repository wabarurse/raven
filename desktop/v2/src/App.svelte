<script lang="ts">
  // One Obsidian-style shell for every screen: the ribbon, then the screen's
  // own panes (explorer / list, tab bar, content, status bar).
  // Global keys: ⌥Space / ⌘K spotlight.
  import AppSidebar from '@ui/components/AppSidebar.svelte'
  import AttachmentScreen from '@ui/components/AttachmentScreen.svelte'
  import ErrorFallback from '@ui/components/ErrorFallback.svelte'
  import Spotlight from '@ui/components/Spotlight.svelte'
  import Toaster from '@ui/components/Toaster.svelte'
  import RefineSetup from '@ui/components/RefineSetup.svelte'
  import GraphScreen from '@ui/features/graph/GraphScreen.svelte'
  import HnoteScreen from '@ui/features/hnotes/HnoteScreen.svelte'
  import NoteScreen from '@ui/features/notes/NoteScreen.svelte'
  import SettingsScreen from '@ui/features/settings/SettingsScreen.svelte'
  import { app } from '@ui/lib/appState.svelte'
  import { useDeepLinks } from '@ui/lib/deepLink.svelte'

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

<div class="knowledge-app">
  <div class="knowledge-window-drag" data-tauri-drag-region></div>
  <AppSidebar />
  <svelte:boundary>
    {#if app.activeView === 'files'}<AttachmentScreen />
    {:else if app.activeView === 'notes'}<NoteScreen />
    {:else if app.activeView === 'hnotes'}<HnoteScreen />
    {:else if app.activeView === 'settings'}<SettingsScreen />
    {:else}<GraphScreen />{/if}
    {#snippet failed(error, reset)}<ErrorFallback {error} {reset} />{/snippet}
  </svelte:boundary>
  <!-- Inside .knowledge-app: the panel's colours are its --workspace-* variables. -->
  {#if app.spotlightOpen}<Spotlight />{/if}
</div>
<RefineSetup />
<Toaster />
