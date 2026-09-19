<script lang="ts">
  // The phone shell: a tab bar (Notes / Handwritten / Graph, as in the Expo
  // app) with full-screen routes pushed over it (a note, an attachment, a
  // handwritten note). Every screen is built from shared/ui components.
  // Swiping in from the left edge goes back, like the native stack did.
  import { FileText, Network, PenLine, Search } from '@lucide/svelte'
  import ErrorFallback from '@ui/components/ErrorFallback.svelte'
  import Spotlight from '@ui/components/Spotlight.svelte'
  import Toaster from '@ui/components/Toaster.svelte'
  import { app } from '@ui/lib/appState.svelte'
  import ActionSheet from './components/ActionSheet.svelte'
  import SyncErrorPill from './components/SyncErrorPill.svelte'
  import { nav, type Tab } from './lib/nav.svelte'
  import FileScreen from './screens/FileScreen.svelte'
  import GraphTab from './screens/GraphTab.svelte'
  import HnoteScreen from './screens/HnoteScreen.svelte'
  import HnotesTab from './screens/HnotesTab.svelte'
  import NoteScreen from './screens/NoteScreen.svelte'
  import NotesTab from './screens/NotesTab.svelte'

  const TABS: { id: Tab; label: string; icon: typeof FileText }[] = [
    { id: 'notes', label: 'Notes', icon: FileText },
    { id: 'hnotes', label: 'Handwritten', icon: PenLine },
    { id: 'graph', label: 'Graph', icon: Network },
  ]
  const top = $derived(nav.top)

  // Edge swipe → back (only when something is pushed; the editor keeps its own gestures elsewhere).
  $effect(() => {
    let swipe: { x: number; y: number } | null = null
    const start = (event: TouchEvent) => {
      const t = event.touches[0]
      swipe = nav.stack.length && t.clientX < 20 ? { x: t.clientX, y: t.clientY } : null
    }
    const end = (event: TouchEvent) => {
      const t = event.changedTouches[0]
      if (swipe && t.clientX - swipe.x > 80 && Math.abs(t.clientY - swipe.y) < 60) nav.back()
      swipe = null
    }
    window.addEventListener('touchstart', start, { passive: true })
    window.addEventListener('touchend', end, { passive: true })
    return () => { window.removeEventListener('touchstart', start); window.removeEventListener('touchend', end) }
  })
</script>

<div class="knowledge-app mobile-app">
  <svelte:boundary>
    {#if top?.kind === 'note'}
      {#key top.id}<NoteScreen id={top.id} offset={top.offset} />{/key}
    {:else if top?.kind === 'file'}
      {#key top.id}<FileScreen id={top.id} />{/key}
    {:else if top?.kind === 'hnote'}
      {#key top.id}<HnoteScreen id={top.id} />{/key}
    {:else}
      <main class="mobile-tab-content">
        {#if nav.tab === 'notes'}<NotesTab />{:else if nav.tab === 'hnotes'}<HnotesTab />{:else}{#key nav.visit}<GraphTab />{/key}{/if}
      </main>
      <!-- Spotlight (WAB-9): a floating button above the tab bar, hidden inside a note. -->
      <button type="button" class="mobile-spotlight-button" aria-label="Open spotlight search" onclick={() => (app.spotlightOpen = true)}><Search size={20} /></button>
      <nav class="mobile-tab-bar" aria-label="TwoZero">
        {#each TABS as tab (tab.id)}
          <button type="button" aria-label={tab.label} aria-current={nav.tab === tab.id ? 'page' : undefined} onclick={() => nav.goTab(tab.id)}>
            <tab.icon size={21} strokeWidth={1.7} /><span>{tab.label}</span>
          </button>
        {/each}
      </nav>
    {/if}
    {#snippet failed(error, reset)}<ErrorFallback {error} {reset} />{/snippet}
  </svelte:boundary>
</div>
{#if app.spotlightOpen}<Spotlight />{/if}
<SyncErrorPill />
<ActionSheet />
<Toaster />
