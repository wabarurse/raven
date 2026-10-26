<script lang="ts">
  // Images, videos and PDFs imported into notes. In the
  // explorer it is a collapsible section (remembered) whose rows open the
  // file; in the reuse dialog it is the whole list and a row inserts it.
  import { ChevronDown, ChevronRight, Download, FileImage, FileText, Film, Pencil } from '@lucide/svelte'
  import { attachmentKind } from '@notes-engine/attachmentTypes'
  import { attachmentTarget } from '@notes-engine/attachments'
  import type { FileAsset } from '@notes-engine/types'
  import { shareAttachment } from '../lib/attachments/runtime'
  import { app } from '../lib/appState.svelte'
  import { renameFile, useFiles } from '../lib/data.svelte'
  import { errorMessage } from '../lib/query.svelte'
  import { readString, writeString } from '../lib/storage'
  import RowActions from './ui/RowActions.svelte'

  let { query = '', oninsert }: { query?: string; oninsert?: (file: FileAsset) => void } = $props()

  const COLLAPSED_KEY = 'twozero.attachments.collapsed'
  const files = useFiles()
  let editing = $state<FileAsset | null>(null)
  let name = $state('')
  let error = $state('')
  // The reuse dialog IS the list, so it never collapses; in the sidebar it starts collapsed.
  // svelte-ignore state_referenced_locally
  let collapsed = $state(!oninsert && readString(COLLAPSED_KEY) !== 'false')
  const visible = $derived(
    (files.data ?? [])
      .filter((file) => attachmentKind(file.mimeType, file.name) && file.name.toLocaleLowerCase().includes(query.toLocaleLowerCase()))
      .sort((a, b) => a.name.localeCompare(b.name)),
  )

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
      error = errorMessage(e, 'could not rename attachment.')
    }
  }
  let nameInput: HTMLInputElement | undefined = $state()
  $effect(() => { if (editing) nameInput?.focus() })
</script>

<!-- Searching hides this section entirely when nothing matches: "ATTACHMENTS 0"
     under a list of note hits is noise. -->
{#if !(query && !visible.length)}
<section class="attachment-catalog" aria-label="attachments" data-collapsed={collapsed ? 'true' : 'false'}>
  <h3 class="attachment-section">
    {#if oninsert}attachments{:else}
      <button type="button" class="attachment-section-toggle" aria-label="attachments" aria-expanded={!collapsed} onclick={toggle}>
        {#if collapsed}<ChevronRight size={13} />{:else}<ChevronDown size={13} />{/if}<span>attachments</span><small aria-hidden="true">{visible.length}</small>
      </button>
    {/if}
  </h3>
  {#if !collapsed}
    {#each visible as file (file.id)}
      {@const k = attachmentKind(file.mimeType, file.name)}
      <div class="attachment-file-row" data-kind={k}>
        <button type="button" class="attachment-file-name" title={file.name + ' · ' + Math.ceil(file.sizeBytes / 1024) + ' kb'} aria-label={(oninsert ? 'insert attachment ' : 'open attachment ') + file.name} onclick={() => (oninsert ? oninsert(file) : app.openEntity('file', file.id))}>
          {#if k === 'pdf'}<FileText size={15} class="attachment-icon attachment-icon-pdf" aria-hidden="true" />{:else if k === 'video'}<Film size={15} class="attachment-icon attachment-icon-video" aria-hidden="true" />{:else}<FileImage size={15} class="attachment-icon attachment-icon-image" aria-hidden="true" />{/if}<span>{file.name}</span>
        </button>
        {#if !oninsert}
          <RowActions name={file.name} actions={[
            { label: 'rename', icon: Pencil, onselect: () => { name = file.name; editing = file; error = '' } },
            { label: 'save original', icon: Download, onselect: () => void shareAttachment(attachmentTarget(file)).catch((e: Error) => (error = e.message)) },
          ]} />
        {/if}
      </div>
    {/each}
    {#if !visible.length}<p class="knowledge-empty-list">{query ? 'no matching attachments' : 'photos, videos and pdfs you import appear here.'}</p>{/if}
  {/if}
  {#if editing}
    <div class="knowledge-dialog-backdrop">
      <!-- svelte-ignore a11y_no_noninteractive_element_to_interactive_role -->
      <form role="dialog" aria-label="rename attachment" class="knowledge-dialog" onsubmit={save}>
        <h2>rename attachment</h2>
        <input bind:this={nameInput} aria-label="attachment name" bind:value={name} />
        <div class="knowledge-dialog-actions"><button type="button" onclick={() => (editing = null)}>cancel</button><button type="submit" disabled={renameFile.pending}>save</button></div>
        {#if error}<p role="alert">{error}</p>{/if}
      </form>
    </div>
  {/if}
  {#if error && !editing}<p role="alert">{error}</p>{/if}
</section>
{/if}
