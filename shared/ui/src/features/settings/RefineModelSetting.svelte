<script lang="ts">
  // WAB-248: Settings → Local AI — the refine model's install state, with
  // Install (the same download as the first-run prompt) and Remove.
  import { describeModel, REFINE_MODEL_NAME, REFINE_MODEL_SIZE } from '@notes-engine/refine'
  import { refineManager, refineView } from '../../lib/refine.svelte'
  import '@v1/components/notes/refine.css'

  const model = $derived(refineView.snapshot.model)
  let removing = $state(false)
  $effect(() => { void refineManager()?.checkModel() })

  async function remove() {
    removing = true
    try { await refineManager()?.remove() } finally { removing = false }
  }
</script>

<h2>Local AI</h2>
<div class="knowledge-setting">
  <div class="knowledge-setting-info">
    <div class="knowledge-setting-name">Refine model</div>
    <div class="knowledge-setting-description">{REFINE_MODEL_NAME} ({REFINE_MODEL_SIZE}) runs on this device with WebGPU — your notes never leave it. The ✦ Refine button uses it to organize a note into headings and lists and fix spelling and grammar.</div>
  </div>
  <div class="knowledge-setting-control">
    {#if model.state === 'ready'}
      <button type="button" class="knowledge-button is-warning" disabled={removing} onclick={remove}>{removing ? 'Removing…' : 'Remove'}</button>
    {:else if model.state !== 'installing' && model.state !== 'checking'}
      <button type="button" class="knowledge-button is-cta" onclick={() => void refineManager()?.install().catch(() => {})}>{model.state === 'error' ? 'Try again' : 'Install'}</button>
    {/if}
  </div>
</div>
{#if model.state === 'installing'}
  <div class="refine-progress" role="progressbar" aria-label="Model download" aria-valuemin="0" aria-valuemax="100" aria-valuenow={Math.round(model.progress * 100)}><i style="width: {Math.round(model.progress * 100)}%"></i></div>
{/if}
<p class="knowledge-setting-note {model.state === 'error' ? 'is-error' : ''}" role="status" aria-label="Refine model status">{describeModel(model)}</p>
