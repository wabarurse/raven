<script lang="ts">
  // The formatting bar shown above the keyboard while editing (the Expo app's
  // MobileNoteToolbar): the shared editor commands, attach, dismiss keyboard.
  // Buttons never take focus, so the editor keeps its selection.
  import { Bold, ChevronsDown, Code, ExternalLink, FileCode, Heading2, Highlighter, Italic, Link2, List, ListOrdered, ListTodo, Paperclip, Quote, Redo2, Search, SquarePlus, Strikethrough, Undo2 } from '@lucide/svelte'
  import type { EditorCommand } from '@ui/lib/editor/surface'

  let { theme, oncommand, onattach, ondismiss }: { theme: 'dark' | 'light'; oncommand: (name: EditorCommand) => void; onattach: () => void; ondismiss: () => void } = $props()

  const ACTIONS: [EditorCommand | 'attach', string, typeof Bold][] = [
    ['undo', 'Undo', Undo2], ['redo', 'Redo', Redo2], ['wiki', 'Internal link', Link2], ['task', 'Checklist', ListTodo], ['attach', 'Attach file', Paperclip],
    ['heading', 'Heading', Heading2], ['bold', 'Bold', Bold], ['italic', 'Italic', Italic], ['strike', 'Strikethrough', Strikethrough], ['highlight', 'Highlight', Highlighter],
    ['quote', 'Quote', Quote], ['code', 'Inline code', Code], ['fence', 'Code block', FileCode], ['bullet', 'Bullet list', List], ['ordered', 'Numbered list', ListOrdered],
    ['link', 'Web link', ExternalLink], ['callout', 'Callout', SquarePlus], ['find', 'Find in note', Search],
  ]
</script>

<div class="mobile-formatting" class:is-light={theme === 'light'} role="toolbar" aria-label="Formatting">
  <div class="mobile-formatting-actions">
    {#each ACTIONS as [name, label, Icon] (name)}
      <button type="button" aria-label={label} onpointerdown={(e) => e.preventDefault()} onmousedown={(e) => e.preventDefault()} onclick={() => (name === 'attach' ? onattach() : oncommand(name))}><Icon size={20} strokeWidth={1.7} /></button>
    {/each}
  </div>
  <button type="button" class="mobile-formatting-dismiss" aria-label="Dismiss keyboard" onpointerdown={(e) => e.preventDefault()} onmousedown={(e) => e.preventDefault()} onclick={ondismiss}><ChevronsDown size={21} strokeWidth={1.7} /></button>
</div>
