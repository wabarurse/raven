<script lang="ts">
  // Settings → Refine: the Anthropic API key that ✦ Refine uses. Save checks
  // the key with a free request (the manager's install) and reports whether it
  // works; Remove key forgets it. The key itself never comes back to the UI.
  import { refineManager, refineView, saveRefineApiKey } from '../../lib/refine.svelte'

  const model = $derived(refineView.snapshot.model)
  const name = $derived(refineManager()?.name ?? 'Claude')
  let key = $state('')
  let saving = $state(false)
  let removing = $state(false)
  $effect(() => { void refineManager()?.checkModel() })

  const status = $derived.by(() => {
    switch (model.state) {
      case 'checking': return 'Checking…'
      case 'missing': return 'No API key yet'
      case 'installing': return model.text
      case 'ready': return `Ready · ${name} through your API key`
      case 'error': return 'Could not use that key: ' + model.message
    }
  })

  async function save() {
    saving = true
    try { await saveRefineApiKey(key.trim()); key = '' } catch { /* the status line shows it */ } finally { saving = false }
  }

  async function remove() {
    removing = true
    try { await refineManager()?.remove() } finally { removing = false }
  }
</script>

<h2>Refine</h2>
<div class="knowledge-setting">
  <div class="knowledge-setting-info">
    <div class="knowledge-setting-name">Anthropic API key</div>
    <div class="knowledge-setting-description">The ✦ Refine button organizes a note (or just the highlighted text) into headings and lists and fixes spelling and grammar with {name}. It needs an API key from console.anthropic.com. The key stays on this device; the text you refine is sent to Anthropic. A refine costs a fraction of a cent.</div>
  </div>
  <div class="knowledge-setting-control">
    {#if model.state === 'ready'}
      <button type="button" class="knowledge-button is-warning" disabled={removing} onclick={remove}>{removing ? 'Removing…' : 'Remove key'}</button>
    {:else if model.state !== 'checking'}
      <input type="password" aria-label="Anthropic API key" placeholder="sk-ant-…" bind:value={key} disabled={saving || model.state === 'installing'} spellcheck="false" autocomplete="off" />
      <button type="button" class="knowledge-button is-cta" disabled={!key.trim() || saving || model.state === 'installing'} onclick={save}>{saving ? 'Checking…' : 'Save'}</button>
      {#if model.state === 'error'}<button type="button" class="knowledge-button" disabled={removing} onclick={remove}>Remove key</button>{/if}
    {/if}
  </div>
</div>
<p class="knowledge-setting-note {model.state === 'error' ? 'is-error' : ''}" role="status" aria-label="Refine status">{status}</p>
