<script lang="ts">
  // Notes tab: the shared explorer (folder tree, search, bookmarks, trash,
  // sort, new note/folder, row actions, attachments) at phone width, with the
  // folder filter the Expo app had.
  import NotesList from '@ui/features/notes/NotesList.svelte'
  import { nav } from '../lib/nav.svelte'
</script>

<div class="mobile-screen mobile-safe-top knowledge-workspace knowledge-theme-dark">
  <NotesList layout="full" vaultName="TwoZero" onselect={(id, offset) => { if (id) nav.openNote(id, offset) }} />
</div>
