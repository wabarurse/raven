<script lang="ts">
  // ⌘O: fuzzy-find a note by title, or create one. ↑↓ move, ↵ opens,
  // shift-↵ (or ↵ with no match) creates, esc dismisses.
  import { X } from '@lucide/svelte'
  import { quickSwitchNotes, type NoteIndex } from '@notes-engine/knowledge'
  import { createNote } from '../../lib/data.svelte'

  let { index, onopen, onclose }: { index: NoteIndex; onopen: (id: string) => void; onclose: () => void } = $props()

  let query = $state('')
  let active = $state(0)
  let error = $state('')
  let input: HTMLInputElement | undefined = $state()
  let list: HTMLDivElement | undefined = $state()
  const results = $derived(quickSwitchNotes(index, query).slice(0, 50))

  $effect(() => { input?.focus() })
  $effect(() => { list?.querySelector(`#note-suggestion-${active}`)?.scrollIntoView({ block: 'nearest' }) })

  function create() {
    createNote.run({ title: query }).then((note) => onopen(note.id), () => (error = 'Could not create note. Please retry.'))
  }

  function onkeydown(e: KeyboardEvent) {
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault()
      active = Math.max(0, Math.min(results.length - 1, active + (e.key === 'ArrowDown' ? 1 : -1)))
    } else if (e.key === 'Enter') {
      e.preventDefault()
      const note = results[active] ?? results[0]
      if ((e.shiftKey || !note) && query.trim()) create()
      else if (note) onopen(note.id)
    } else if (e.key === 'Escape') {
      e.preventDefault()
      onclose()
    }
  }
</script>

<div class="overlay" role="presentation" onmousedown={onclose}>
  <div role="dialog" aria-label="Quick switcher" tabindex="-1" class="palette" onmousedown={(e) => e.stopPropagation()}>
    <div class="palette-input">
      <input
        bind:this={input}
        aria-label="Find or create a note"
        role="combobox"
        aria-expanded="true"
        aria-controls="note-suggestions"
        aria-activedescendant={'note-suggestion-' + active}
        value={query}
        oninput={(e) => { active = 0; query = e.currentTarget.value }}
        placeholder="find or create a note…"
        autocomplete="off"
        data-1p-ignore
        data-lpignore="true"
        {onkeydown}
      />
      <button type="button" class="icon-button" aria-label="Close quick switcher" onclick={onclose}><X size={13} /></button>
    </div>
    <div bind:this={list} id="note-suggestions" role="listbox" aria-label="Notes" class="palette-results">
      {#each results as note, i (note.id)}
        <button type="button" id={'note-suggestion-' + i} role="option" aria-selected={i === active} class="palette-row" class:active={i === active} onmousemove={() => (active = i)} onclick={() => onopen(note.id)}><span class="path">{note.title}</span></button>
      {/each}
    </div>
    {#if query.trim() && !results.length}
      <button type="button" class="text-button palette-create" onclick={create}>create “{query}”</button>
    {/if}
    <div class="footer-bar"><span>↑↓ to navigate</span><span>↵ to open</span><span>shift ↵ to create</span><span>esc to dismiss</span></div>
    {#if error}<p class="notice error" role="alert">{error}</p>{/if}
  </div>
</div>
