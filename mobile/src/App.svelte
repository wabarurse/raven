<script lang="ts">
  // The phone shell: two tabs (Notes, Handwritten) with full-screen routes
  // pushed over them (a note, an attachment, a handwritten note), each with
  // its own back button. Every screen is built from shared/ui components.
  import { FileText, PenLine } from '@lucide/svelte'
  import ErrorFallback from '@ui/components/ErrorFallback.svelte'
  import Toaster from '@ui/components/Toaster.svelte'
  import ActionSheet from './components/ActionSheet.svelte'
  import SyncErrorPill from './components/SyncErrorPill.svelte'
  import { nav, type Tab } from './lib/nav.svelte'
  import FileScreen from './screens/FileScreen.svelte'
  import HnoteScreen from './screens/HnoteScreen.svelte'
  import HnotesTab from './screens/HnotesTab.svelte'
  import NoteScreen from './screens/NoteScreen.svelte'
  import NotesTab from './screens/NotesTab.svelte'

  const TABS: { id: Tab; label: string; icon: typeof FileText }[] = [
    { id: 'notes', label: 'Notes', icon: FileText },
    { id: 'hnotes', label: 'Handwritten', icon: PenLine },
  ]
  const top = $derived(nav.top)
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
        {#if nav.tab === 'notes'}<NotesTab />{:else}<HnotesTab />{/if}
      </main>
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
<!-- List screens show sync state in their footer; pushed screens get the pill. -->
{#if top}<SyncErrorPill />{/if}
<ActionSheet />
<Toaster />
