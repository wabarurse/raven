<script lang="ts">
  // One Obsidian-style shell for every screen: the ribbon, then the screen's
  // own panes (explorer / list, tab bar, content, status bar).
  // Global keys: ⌥Space / ⌘K spotlight; ⌘= / ⌘- / ⌘0 interface zoom.
  import AppSidebar from '@ui/components/AppSidebar.svelte'
  import AttachmentScreen from '@ui/components/AttachmentScreen.svelte'
  import ErrorFallback from '@ui/components/ErrorFallback.svelte'
  import Spotlight from '@ui/components/Spotlight.svelte'
  import Toaster from '@ui/components/Toaster.svelte'
  import NoteScreen from '@ui/features/notes/NoteScreen.svelte'
  import SettingsScreen from '@ui/features/settings/SettingsScreen.svelte'
  import { app } from '@ui/lib/appState.svelte'
  import { useDeepLinks } from '@ui/lib/deepLink.svelte'
  import { applyZoomAction, restoreZoom, zoomKeyAction } from '@ui/lib/uiZoom'

  useDeepLinks()

  $effect(() => {
    restoreZoom()
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.defaultPrevented || e.isComposing) return
      const zoom = zoomKeyAction(e)
      if (zoom) { e.preventDefault(); applyZoomAction(zoom); return }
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
    <!-- Notes, handwritten notes and the graph share one workspace (one tab strip). -->
    {#if app.activeView === 'files'}<AttachmentScreen />
    {:else if app.activeView === 'settings'}<SettingsScreen />
    {:else}<NoteScreen />{/if}
    {#snippet failed(error, reset)}<ErrorFallback {error} {reset} />{/snippet}
  </svelte:boundary>
  <!-- Inside .knowledge-app: the panel's colours are its --workspace-* variables. -->
  {#if app.spotlightOpen}<Spotlight />{/if}
</div>
<Toaster />
