<script lang="ts">
  // The handwritten-notes sidebar (view-only mirror of the iPad), shown in the
  // workspace's sidebar slot when the rail is on Handwritten. Selecting a row
  // opens the note as a tab in the shared tab strip (NoteScreen).
  import { PenLine } from '@lucide/svelte'
  import PaneResizeHandle from '../../components/ui/PaneResizeHandle.svelte'
  import SyncStatus from '../../components/SyncStatus.svelte'
  import { useHnotes } from '../../lib/data.svelte'
  import { errorMessage } from '../../lib/query.svelte'
  import { readString, writeString } from '../../lib/storage'

  let { selectedId, onselect }: { selectedId?: string; onselect: (id: string) => void } = $props()

  const hnotes = useHnotes()
  let width = $state(Math.max(220, Math.min(480, Number(readString('twozero.hnotes.width')) || 280)))
  const formatDate = (iso: string) => new Date(iso).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })
</script>

<aside class="knowledge-files" aria-label="handwritten notes" style="width: {width}px">
  <PaneResizeHandle label="resize list" value={width} onchange={(next) => { width = next; writeString('twozero.hnotes.width', String(next)) }} />
  <div class="knowledge-file-strip" data-tauri-drag-region></div>
  <div class="knowledge-file-places"><span class="knowledge-pane-title">handwritten</span></div>
  <div class="knowledge-file-scroll">
    {#if hnotes.isError}
      <p class="knowledge-empty-list" role="alert">{errorMessage(hnotes.error, 'could not load handwritten notes.')}</p>
      <button type="button" class="knowledge-button" onclick={() => hnotes.refetch()}>try again</button>
    {:else if hnotes.isSuccess && hnotes.data?.length === 0}
      <p class="knowledge-empty-list">no handwritten notes yet. create one on your ipad.</p>
    {/if}
    {#each hnotes.data ?? [] as item (item.id)}
      <div class="knowledge-file-row {selectedId === item.id ? 'is-selected' : ''}" style="padding-left: 12px">
        <button type="button" class="knowledge-file-name" aria-current={selectedId === item.id ? 'true' : undefined} onclick={() => onselect(item.id)}>
          <PenLine size={13} /><span>{item.title ?? 'untitled'}</span>
        </button>
        <span class="knowledge-file-meta">{formatDate(item.updatedAt)}</span>
      </div>
    {/each}
  </div>
  <div class="knowledge-vault"><span>raven</span><SyncStatus compact /></div>
</aside>
