<script lang="ts">
  // The phone shell: two tabs (Notes, Handwritten) with full-screen routes
  // pushed over them (a note, an attachment, a handwritten note), each with
  // its own back button. Every screen is built from shared/ui components.
  //
  // The stack renders as layers rather than one screen at a time, so a push
  // can slide in over the screen it came from, a back can slide off it, and an
  // edge-swipe can drag between the two (src/lib/screenTransition.ts).
  import { FileText, PenLine } from '@lucide/svelte'
  import { fade } from 'svelte/transition'
  import { getLastSyncedAt, getSyncStatus, subscribeSyncStatus } from '@notes-engine'
  import ErrorFallback from '@ui/components/ErrorFallback.svelte'
  import Toaster from '@ui/components/Toaster.svelte'
  import { useNotes } from '@ui/lib/data.svelte'
  import ActionSheet from './components/ActionSheet.svelte'
  import SyncErrorPill from './components/SyncErrorPill.svelte'
  import { impact } from './lib/haptics'
  import { nav, type Entry, type Tab } from './lib/nav.svelte'
  import { edgeSwipe, layerMotion, screenIn, screenOut } from './lib/screenTransition'
  import FileScreen from './screens/FileScreen.svelte'
  import FirstRun from './screens/FirstRun.svelte'
  import HnoteScreen from './screens/HnoteScreen.svelte'
  import HnotesTab from './screens/HnotesTab.svelte'
  import NoteScreen from './screens/NoteScreen.svelte'
  import NotesTab from './screens/NotesTab.svelte'

  const TABS: { id: Tab; label: string; icon: typeof FileText }[] = [
    { id: 'notes', label: 'notes', icon: FileText },
    { id: 'hnotes', label: 'handwritten', icon: PenLine },
  ]

  // Layer 0 is the tab shell; the pushed routes sit over it, newest last.
  const layers = $derived<(Entry | null)[]>([null, ...nav.stack])
  const last = $derived(layers.length - 1)

  // A phone that has never synced has no rows to show and no way to say so.
  const notes = useNotes()
  let syncedAt = $state(getLastSyncedAt())
  let status = $state(getSyncStatus())
  $effect(() => subscribeSyncStatus(() => { syncedAt = getLastSyncedAt(); status = getSyncStatus() }))
  const firstRun = $derived(!syncedAt && status !== 'error' && !nav.depth && !(notes.data ?? []).length)

  function goTab(tab: Tab) {
    if (nav.tab !== tab || nav.depth) impact('light')
    nav.goTab(tab)
  }
</script>

<div class="knowledge-app mobile-app" use:edgeSwipe>
  <svelte:boundary>
    {#if firstRun}
      <FirstRun />
    {:else}
      <div class="mobile-stack" class:is-dragging={nav.dragging} style="--drag: {nav.drag}">
        {#each layers as layer, i (layer?.key ?? 'tabs')}
          <!-- A covered layer stays mounted (so a back reveals it instantly and
               keeps its scroll) but is inert and out of the accessibility
               tree: nothing under the top screen is reachable. -->
          <div class="mobile-layer" class:is-under={i < last} class:is-top={i === last}
            inert={i < last} aria-hidden={i < last ? 'true' : undefined}
            use:layerMotion={i < last} in:screenIn out:screenOut>
            {#if layer === null}
              <main class="mobile-tab-content">
                <!-- Fade the arriving tab in; the old one leaves at once, so
                     there is never a second copy of a list in the DOM. -->
                {#key nav.tab}
                  <div class="mobile-tab-pane" in:fade={{ duration: 120 }}>
                    {#if nav.tab === 'notes'}<NotesTab />{:else}<HnotesTab />{/if}
                  </div>
                {/key}
              </main>
              <nav class="mobile-tab-bar" aria-label="raven">
                {#each TABS as tab (tab.id)}
                  <button type="button" aria-label={tab.label} aria-current={nav.tab === tab.id && !nav.depth ? 'page' : undefined} onclick={() => goTab(tab.id)}>
                    <tab.icon size={21} strokeWidth={1.7} /><span>{tab.label}</span>
                  </button>
                {/each}
              </nav>
            {:else if layer.kind === 'note'}
              <NoteScreen id={layer.id} offset={layer.offset} initialMode={layer.mode} focusBody={layer.focusBody} />
            {:else if layer.kind === 'file'}
              <FileScreen id={layer.id} />
            {:else}
              <HnoteScreen id={layer.id} />
            {/if}
          </div>
        {/each}
      </div>
    {/if}
    {#snippet failed(error, reset)}<ErrorFallback {error} {reset} />{/snippet}
  </svelte:boundary>
</div>
<!-- List screens show sync state in their footer; pushed screens get the pill. -->
{#if nav.depth}<SyncErrorPill />{/if}
<ActionSheet />
<Toaster />
