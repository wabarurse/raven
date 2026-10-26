<script lang="ts">
  // The bar above the keyboard while editing: the core formatting commands,
  // attach, and dismiss keyboard. Buttons never take focus, so the editor
  // keeps its selection.
  import { Bold, ChevronsDown, Heading2, ListTodo, Paperclip, Redo2, Undo2 } from '@lucide/svelte'
  import type { EditorCommand } from '@ui/lib/editor/surface'

  let { oncommand, onattach, ondismiss }: { oncommand: (name: EditorCommand) => void; onattach: () => void; ondismiss: () => void } = $props()

  const ACTIONS: [EditorCommand | 'attach', string, typeof Bold][] = [
    ['undo', 'undo', Undo2], ['redo', 'redo', Redo2], ['heading', 'heading', Heading2],
    ['bold', 'bold', Bold], ['task', 'checklist', ListTodo], ['attach', 'attach file', Paperclip],
  ]
</script>

<div class="mobile-formatting" role="toolbar" aria-label="formatting">
  {#each ACTIONS as [name, label, Icon] (name)}
    <button type="button" aria-label={label} onpointerdown={(e) => e.preventDefault()} onmousedown={(e) => e.preventDefault()} onclick={() => (name === 'attach' ? onattach() : oncommand(name))}><Icon size={20} strokeWidth={1.7} /></button>
  {/each}
  <span class="mobile-grow"></span>
  <button type="button" class="mobile-formatting-dismiss" aria-label="dismiss keyboard" onpointerdown={(e) => e.preventDefault()} onmousedown={(e) => e.preventDefault()} onclick={ondismiss}><ChevronsDown size={21} strokeWidth={1.7} /></button>
</div>
