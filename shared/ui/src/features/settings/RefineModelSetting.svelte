<script lang="ts">
  // WAB-248: Settings → Local AI — the refine model's install state, with
  // Install (the same download as the first-run prompt) and Remove.
  import { describeModel } from '@notes-engine/refine'
  import RefineModelChoice from '../../components/RefineModelChoice.svelte'
  import { refineManager, refineView } from '../../lib/refine.svelte'
  import '@v1/components/notes/refine.css'

  const model = $derived(refineView.snapshot.model)
  const spec = $derived(refineView.snapshot.spec)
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
    <div class="knowledge-setting-name">Refine model · {spec.name}</div>
    <div class="knowledge-setting-description">Gemma, Google's open model, runs on this device with WebGPU — your notes never leave it. The ✦ Refine button uses it to organize a note and fix spelling and grammar. Switching models downloads the new one and removes the old.</div>
  </div>
  <div class="knowledge-setting-control">
    {#if model.state === 'ready'}
      <button type="button" class="knowledge-button is-warning" disabled={removing} onclick={remove}>{removing ? 'Removing…' : 'Remove'}</button>
    {:else if model.state !== 'installing' && model.state !== 'checking'}
      <button type="button" class="knowledge-button is-cta" onclick={() => void refineManager()?.install().catch(() => {})}>{model.state === 'error' ? 'Try again' : `Install ${spec.name}`}</button>
    {/if}
  </div>
</div>
<RefineModelChoice disabled={model.state === 'installing'} />
{#if model.state === 'installing'}
  <div class="refine-progress" role="progressbar" aria-label="Model download" aria-valuemin="0" aria-valuemax="100" aria-valuenow={Math.round(model.progress * 100)}><i style="width: {Math.round(model.progress * 100)}%"></i></div>
{/if}
<p class="knowledge-setting-note {model.state === 'error' ? 'is-error' : ''}" role="status" aria-label="Refine model status">{describeModel(model, spec)}</p>
