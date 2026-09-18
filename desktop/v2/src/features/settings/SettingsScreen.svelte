<script lang="ts">
  // Connections. Google: Connect opens the consent page in the system browser
  // and polls /api/connections until the row appears (WAB-179); the OAuth
  // callback's `twozero://connected/google` deep link also lands here.
  // WAB-230: the Linear login was removed; Linear issue links still work.
  import { apiBaseUrl } from '../../lib/config'
  import { CONNECT_POLL_TIMEOUT_MS, deleteConnection, useConnections, type ConnectionWait } from '../../lib/data.svelte'
  import { errorMessage } from '../../lib/query.svelte'

  let wait = $state<ConnectionWait | null>(null)
  const connections = useConnections(() => wait)
  const google = $derived((connections.data ?? []).find((c) => c.application === 'google'))

  // Stop waiting once the row is there (so a later Disconnect does not
  // restart polling) or when the backend's OAuth state would have expired.
  $effect(() => {
    if (!wait) return
    if (google) { wait = null; return }
    const remaining = wait.startedAt + CONNECT_POLL_TIMEOUT_MS - Date.now()
    const timer = window.setTimeout(() => (wait = null), Math.max(0, remaining))
    return () => window.clearTimeout(timer)
  })

  function connectGoogle() {
    wait = { application: 'google', startedAt: Date.now() }
    // Opens in the system browser (window.open is routed to the OS).
    window.open(`${apiBaseUrl()}/api/connections/google/start`)
  }
</script>

<div class="settings-screen">
  <nav class="rail" aria-label="Settings sections">
    <h2>settings</h2>
    <button type="button" aria-current="page">connections</button>
  </nav>
  <section class="settings-content" aria-label="Connections">
    <div class="list-heading">connections</div>
    <div class="connection-row">
      <div>
        <h3>google</h3>
        <p class="muted">calendar + tasks sync</p>
      </div>
      {#if google}
        <button type="button" class="push-right" onclick={() => deleteConnection.mutate(google.id)}>disconnect</button>
      {:else}
        <button type="button" class="primary push-right" onclick={connectGoogle}>connect</button>
      {/if}
    </div>
    {#if !google && wait}
      <p class="hint" role="status"><span class="status-dot live spin-pulse"></span>waiting for you to finish signing in with Google in your browser…</p>
    {/if}
    {#if google}
      <dl class="connection-meta">
        <div><dt>connected as</dt><dd>{google.displayName ?? 'unknown account'}</dd></div>
        <div><dt>scopes</dt><dd>{google.scopes.join(', ')}</dd></div>
      </dl>
    {/if}
    {#if connections.isError}
      <p class="notice error" role="alert">{errorMessage(connections.error, 'Could not load connections.')}</p>
      <button type="button" class="text-button" onclick={() => connections.refetch()}>retry</button>
    {/if}
  </section>
</div>
