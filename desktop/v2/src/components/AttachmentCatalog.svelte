<script lang="ts">
  // Images and PDFs imported into notes. In the explorer it is a collapsible
  // section (remembered) whose rows open the file; in the reuse dialog it is
  // the whole list and a row inserts the attachment into the note.
  import { ChevronDown, ChevronRight, Download, FileImage, FileText, Pencil } from '@lucide/svelte'
  import { attachmentTarget } from '@notes-engine/attachments'
  import type { FileAsset } from '@notes-engine/types'
  import { shareAttachment } from '@v1/components/attachments/runtime'
  import { app } from '../lib/appState.svelte'
  import { renameFile, useFiles } from '../lib/data.svelte'
  import { errorMessage } from '../lib/query.svelte'
  import { readString, writeString } from '../lib/storage'
  import Dialog from './ui/Dialog.svelte'
  import RowActions from './ui/RowActions.svelte'

  let { query = '', oninsert }: { query?: string; oninsert?: (file: FileAsset) => void } = $props()

  const COLLAPSED_KEY = 'twozero.attachments.collapsed'
  const files = useFiles()
  let editing = $state<FileAsset | null>(null)
  let name = $state('')
  let error = $state('')
  // The reuse dialog IS the list, so it never collapses; in the explorer it starts collapsed.
  // svelte-ignore state_referenced_locally
  let collapsed = $state(!oninsert && readString(COLLAPSED_KEY) !== 'false')
  const visible = $derived(
    (files.data ?? [])
      .filter((file) => (file.mimeType.startsWith('image/') || file.mimeType === 'application/pdf') && file.name.toLocaleLowerCase().includes(query.toLocaleLowerCase()))
      .sort((a, b) => a.name.localeCompare(b.name)),
  )
  const kind = (mimeType: string): 'image' | 'pdf' => (mimeType === 'application/pdf' ? 'pdf' : 'image')

  function toggle() {
    collapsed = !collapsed
    writeString(COLLAPSED_KEY, String(collapsed))
  }

  async function save(event: SubmitEvent) {
    event.preventDefault()
    if (!editing) return
    try {
      await renameFile.run(editing.id, name)
      editing = null
    } catch (e) {
      error = errorMessage(e, 'Could not rename attachment.')
    }
  }
</script>

<section class="attachment-catalog" aria-label="Attachments" data-collapsed={collapsed ? 'true' : 'false'}>
  {#if oninsert}
    <div class="list-heading">attachments <span class="count">{visible.length}</span></div>
  {:else}
    <button type="button" class="fold-toggle" aria-label="Attachments" aria-expanded={!collapsed} onclick={toggle}>
      {#if collapsed}<ChevronRight size={12} />{:else}<ChevronDown size={12} />{/if}<span>attachments</span><span class="count" aria-hidden="true">{visible.length}</span>
    </button>
  {/if}
  {#if !collapsed}
    {#each visible as file (file.id)}
      {@const k = kind(file.mimeType)}
      <div class="explorer-row attachment-row" data-kind={k}>
        <button type="button" class="explorer-name" title={file.name + ' · ' + Math.ceil(file.sizeBytes / 1024) + ' KB'} aria-label={(oninsert ? 'Insert attachment ' : 'Open attachment ') + file.name} onclick={() => (oninsert ? oninsert(file) : app.openEntity('file', file.id))}>
          {#if k === 'pdf'}<FileText size={13} aria-hidden="true" />{:else}<FileImage size={13} aria-hidden="true" />{/if}<span>{file.name}</span>
        </button>
        {#if !oninsert}
          <RowActions name={file.name} actions={[
            { label: 'rename', icon: Pencil, onselect: () => { name = file.name; editing = file; error = '' } },
            { label: 'save original', icon: Download, onselect: () => void shareAttachment(attachmentTarget(file)).catch((e: Error) => (error = e.message)) },
          ]} />
        {/if}
      </div>
    {/each}
    {#if files.isSuccess && !visible.length}<p class="empty-state">{query ? 'no matching attachments' : 'photos and PDFs you import appear here.'}</p>{/if}
  {/if}
  {#if error && !editing}<p class="notice error" role="alert">{error}</p>{/if}
</section>

{#if editing}
  <Dialog label="Rename attachment" title="rename attachment" onclose={() => (editing = null)}>
    <form id="rename-attachment" onsubmit={save}>
      <!-- svelte-ignore a11y_autofocus -->
      <input aria-label="Attachment name" bind:value={name} autofocus autocomplete="off" data-1p-ignore data-lpignore="true" />
      {#if error}<p class="notice error" role="alert">{error}</p>{/if}
    </form>
    {#snippet footer()}
      <button type="button" onclick={() => (editing = null)}>cancel</button>
      <button type="submit" form="rename-attachment" class="primary" disabled={renameFile.pending}>save</button>
    {/snippet}
  </Dialog>
{/if}
