<script lang="ts">
  // Opening a file entity (spotlight, graph, a file link) shows it in the
  // shared lightbox / PDF reader; closing it goes back to notes.
  import { attachmentTarget } from '@notes-engine/attachments'
  import { openAttachment } from '@v1/components/attachments/preview'
  import { untrack } from 'svelte'
  import { app } from '../lib/appState.svelte'
  import { useFiles } from '../lib/data.svelte'

  const files = useFiles()
  const file = $derived((files.data ?? []).find((f) => f.id === app.selectedByView.files))
  const fileId = $derived(file?.id)

  // Re-open only when the id changes, not when a refetch returns a new object.
  $effect(() => {
    if (!fileId) return
    const current = untrack(() => file)
    return current ? openAttachment(attachmentTarget(current), () => app.setActiveView('notes')) : undefined
  })
</script>

<div class="knowledge-empty">
  <p>{files.isLoading ? 'Opening attachment…' : (file?.name ?? 'Attachment unavailable. Sync and retry.')}</p>
  <button type="button" onclick={() => app.setActiveView('notes')}>Back to notes</button>
</div>
