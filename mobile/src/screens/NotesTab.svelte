<script lang="ts">
  // Notes tab: the shared explorer (folder tree, search, bookmarks, sort,
  // Trash in its "⋯" menu, attachments) at phone width. Long-press a row for
  // its actions.
  import NotesList from '@ui/features/notes/NotesList.svelte'
  import { installRowLongPress } from '../lib/longPress'
  import { nav } from '../lib/nav.svelte'

  $effect(() => installRowLongPress())
</script>

<div class="mobile-screen mobile-safe-top knowledge-workspace knowledge-theme-dark">
  <NotesList layout="full" vaultName="TwoZero" onselect={(id, offset) => { if (id) nav.openNote(id, offset) }} />
</div>
