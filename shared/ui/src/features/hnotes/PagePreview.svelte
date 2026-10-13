<script lang="ts">
  let { url, number }: { url: string | null; number: number } = $props()
  let failed = $state(false)
  let attempt = $state(0)
  const source = $derived(url && attempt && /^https?:/.test(url) ? `${url}${url.includes('?') ? '&' : '?'}retry=${attempt}` : url)
  $effect(() => { void url; failed = false; attempt = 0 })
</script>

{#if source}
  <figure>
    {#if failed}
      <div class="knowledge-hnote-placeholder" role="status">
        <span>Page {number} — preview could not load</span>
        <button type="button" class="knowledge-button" onclick={() => { failed = false; attempt++ }}>Retry page {number}</button>
      </div>
    {:else}
      <img src={source} alt={`Page ${number}`} loading="lazy" decoding="async" onerror={() => (failed = true)} />
    {/if}
    <figcaption>Page {number}</figcaption>
  </figure>
{:else}
  <div class="knowledge-hnote-placeholder">Page {number} — no preview yet</div>
{/if}

<style>
  figure { margin: 0; width: 100%; max-width: 820px; flex-shrink: 0; }
  figure img { display: block; width: 100%; height: auto; }
  figcaption { text-align: center; color: var(--workspace-muted); font-size: 11px; padding-top: 8px; }
  .knowledge-hnote-placeholder { flex-direction: column; gap: 12px; flex-shrink: 0; }
</style>
