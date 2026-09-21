<script lang="ts">
  // WAB-248: which Gemma Refine runs — a card per model, the one that suits
  // this device marked Recommended, a model the device cannot run disabled.
  // Used by the first-launch onboarding and Settings → Local AI.
  import { canRunRefineModel, REFINE_MODELS } from '@notes-engine/refine'
  import { chooseRefineModel, refineView } from '../lib/refine.svelte'

  let { disabled = false }: { disabled?: boolean } = $props()
  const chosen = $derived(refineView.snapshot.spec.id)
</script>

<div class="refine-models" role="radiogroup" aria-label="Refine model">
  {#each REFINE_MODELS as spec (spec.id)}
    {@const runnable = canRunRefineModel(spec, refineView.memoryGB)}
    <label class="refine-model" class:is-chosen={chosen === spec.id} class:is-unavailable={!runnable}>
      <input type="radio" name="refine-model" value={spec.id} checked={chosen === spec.id} disabled={disabled || !runnable} onchange={() => chooseRefineModel(spec)} />
      <span class="refine-model-body">
        <span class="refine-model-name">{spec.name}{#if refineView.recommended.id === spec.id}<em>Recommended</em>{/if}</span>
        <span class="refine-model-meta">{spec.size} · {runnable ? spec.blurb : `Needs ${spec.minMemoryGB} GB of memory — this device has ${refineView.memoryGB || 'less'}${refineView.memoryGB ? ' GB' : ''}.`}</span>
      </span>
    </label>
  {/each}
</div>
