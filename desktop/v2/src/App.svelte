<script lang="ts">
  // v1's App shell: Notes/Files/Graph use the compact `knowledge-app` frame
  // with the 42px ribbon; Handwritten and Settings use the sidebar shell.
  // Global keys: ⌥Space / ⌘K spotlight, ⌘B primary sidebar.
  import AppSidebar from './components/AppSidebar.svelte'
  import AttachmentScreen from './components/AttachmentScreen.svelte'
  import ErrorFallback from './components/ErrorFallback.svelte'
  import Spotlight from './components/Spotlight.svelte'
  import Toaster from './components/Toaster.svelte'
  import GraphScreen from './features/graph/GraphScreen.svelte'
  import HnoteScreen from './features/hnotes/HnoteScreen.svelte'
  import NoteScreen from './features/notes/NoteScreen.svelte'
  import SettingsScreen from './features/settings/SettingsScreen.svelte'
  import { app } from './lib/appState.svelte'
  import { useDeepLinks } from './lib/deepLink.svelte'
  import { readString, writeString } from './lib/storage'

  useDeepLinks()

  let sidebarOpen = $state(readString('twozero.sidebar') !== 'collapsed')
  function toggleSidebar() {
    sidebarOpen = !sidebarOpen
    writeString('twozero.sidebar', sidebarOpen ? 'expanded' : 'collapsed')
  }
  const knowledge = $derived(app.activeView === 'notes' || app.activeView === 'files' || app.activeView === 'graph')

  $effect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.defaultPrevented || e.isComposing) return
      const altSpace = e.altKey && (e.code === 'Space' || e.key === ' ')
      const cmdK = (e.metaKey || e.ctrlKey) && (e.key === 'k' || e.key === 'K')
      if (altSpace || cmdK) { e.preventDefault(); app.spotlightOpen = !app.spotlightOpen }
      else if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'b' && !knowledge) { e.preventDefault(); toggleSidebar() }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  })
</script>

{#snippet content()}
  <svelte:boundary>
    {#if app.activeView === 'files'}<AttachmentScreen />
    {:else if app.activeView === 'notes'}<NoteScreen />
    {:else if app.activeView === 'hnotes'}<HnoteScreen />
    {:else if app.activeView === 'settings'}<SettingsScreen />
    {:else}<GraphScreen />{/if}
    {#snippet failed(error, reset)}<ErrorFallback {error} {reset} />{/snippet}
  </svelte:boundary>
{/snippet}

<div class="group/sidebar-wrapper flex h-full min-h-0 w-full" style="--sidebar-width: 16rem; --sidebar-width-icon: 3rem">
  {#if knowledge}
    <div class="knowledge-app">
      <div class="knowledge-window-drag" data-tauri-drag-region></div>
      <AppSidebar compact />
      {@render content()}
    </div>
  {:else}
    <AppSidebar open={sidebarOpen} ontoggle={toggleSidebar} />
    <main class="bg-background relative flex w-full min-w-0 flex-1 flex-col overflow-hidden">
      <div class="h-7 shrink-0" data-tauri-drag-region></div>
      <div class="flex min-h-0 flex-1 overflow-hidden">{@render content()}</div>
    </main>
  {/if}
</div>
{#if app.spotlightOpen}<Spotlight />{/if}
<Toaster />
