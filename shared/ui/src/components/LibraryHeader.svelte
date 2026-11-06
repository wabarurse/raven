<script lang="ts">
  import { ArrowDownAZ, ArrowLeft, Bookmark, FilePlus2, Files, Search, SquarePen, Trash2, X } from '@lucide/svelte'
  import Menu from './ui/Menu.svelte'
  import MenuItem from './ui/MenuItem.svelte'

  let { label, searchLabel, layout, section = $bindable('files'), query = $bindable(''), sort = $bindable('updated'),
    oncreate, creating = false, trashCount, desktopSearch = false, onsort = () => {} }: {
    label: string; searchLabel: string; layout: 'pane' | 'full'; section?: string; query?: string; sort?: string
    oncreate?: () => void; creating?: boolean; trashCount?: number; desktopSearch?: boolean; onsort?: (sort: string) => void
  } = $props()
  const sorts = [['title', 'file name (a to z)'], ['updated', 'modified time (new to old)'], ['created', 'created time (new to old)']] as const
  let input: HTMLInputElement | undefined = $state()
  $effect(() => { input?.focus() })
</script>

{#snippet sortMenu()}
  <Menu label="change sort order" class="knowledge-icon" contentClass="knowledge-sort-menu">
    {#snippet trigger()}<ArrowDownAZ size={17} />{/snippet}
    {#each sorts as [value, title] (value)}
      <MenuItem onselect={() => { sort = value; onsort(value) }}>{sort === value ? '✓ ' : ''}{title}</MenuItem>
    {/each}
  </Menu>
{/snippet}

{#if layout === 'full'}
  <div class="knowledge-file-tabs">
    <span class="knowledge-pane-title mobile-pane-title">{section === 'files' ? label : section === 'search' ? 'search' : section === 'trash' ? 'trash' : 'bookmarks'}</span>
    {#if section === 'trash'}
      <button type="button" class="knowledge-icon" aria-label="back to files" onclick={() => (section = 'files')}><ArrowLeft size={17} /></button>
    {:else}
      {#each [['files', Files, 'files'], ['search', Search, searchLabel], ['bookmarks', Bookmark, 'bookmarks']] as const as [id, Icon, title] (id)}
        <button type="button" class="knowledge-icon" aria-label={title} title={title} aria-pressed={section === id} onclick={() => (section = id)}><Icon size={17} /></button>
      {/each}
    {/if}
    <span class="knowledge-tab-space"></span>
    {#if section === 'files'}
      {#if trashCount !== undefined}<button type="button" class="knowledge-icon" aria-label={'trash (' + trashCount + ')'} title="trash" onclick={() => (section = 'trash')}><Trash2 size={17} /></button>{/if}
      {#if oncreate}<button type="button" class="knowledge-icon" aria-label="+ new" title="new note" disabled={creating} onclick={oncreate}><FilePlus2 size={17} /></button>{/if}
      {@render sortMenu()}
    {/if}
  </div>
{:else}
  <div class="knowledge-file-strip" data-tauri-drag-region>
    {#if oncreate}<button type="button" class="knowledge-icon" aria-label="+ new" title="new note" disabled={creating} onclick={oncreate}><SquarePen size={17} /></button>{/if}
    {#if desktopSearch}{@render sortMenu()}{/if}
  </div>
  <div class="knowledge-file-places" class:has-search={desktopSearch} role="tablist" aria-label="show">
    {#each [['files', label], ['bookmarks', 'bookmarks'], ...(trashCount !== undefined ? [['trash', 'trash']] : []), ...(desktopSearch ? [['search', 'search']] : [])] as [id, title] (id)}
      <button type="button" role="tab" aria-selected={section === id} onclick={() => (section = id)}>{title}</button>
    {/each}
    {#if !desktopSearch}<span class="knowledge-tab-space"></span>{@render sortMenu()}{/if}
  </div>
{/if}
{#if section === 'search'}
  <div class="knowledge-search">
    <Search size={15} />
    <input bind:this={input} aria-label={searchLabel} placeholder={searchLabel} bind:value={query}
      type="search" autocorrect="off" autocapitalize="none" autocomplete="off" spellcheck="false" enterkeyhint="search" />
    {#if query}<button type="button" class="knowledge-search-clear" aria-label="clear search" onclick={() => { query = ''; input?.focus() }}><X size={14} /></button>{/if}
  </div>
{/if}
{#if layout === 'full' && (section === 'bookmarks' || section === 'trash')}<div class="knowledge-section-label">{section === 'trash' ? 'trash' : 'bookmarks'}</div>{/if}

<style>
  .has-search { gap: 12px; }
  .has-search > [role=tab] { white-space: nowrap; flex-shrink: 0; }
  .has-search > [role=tab]:first-child { min-width: 0; flex-shrink: 1; overflow: hidden; text-overflow: ellipsis; }
</style>
