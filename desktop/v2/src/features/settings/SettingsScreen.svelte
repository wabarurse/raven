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

<div class="flex-1 overflow-y-auto">
  <div class="mx-auto flex max-w-xl flex-col gap-6 px-10 py-10">
    <h1 class="text-xl font-medium text-neutral-100">Settings</h1>
    <div class="flex flex-col gap-3 rounded-lg border border-neutral-800 bg-neutral-900 p-4">
      <div class="flex items-center justify-between">
        <div>
          <p class="text-sm font-medium text-neutral-200">Google</p>
          <p class="text-xs text-neutral-500">Calendar + Tasks sync</p>
        </div>
        {#if google}
          <button type="button" onclick={() => deleteConnection.mutate(google.id)} class="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 transition-colors hover:bg-red-900/40 hover:text-red-300">Disconnect</button>
        {:else}
          <button type="button" onclick={connectGoogle} class="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 transition-colors hover:bg-neutral-700">Connect</button>
        {/if}
      </div>
      {#if !google && wait}<p class="text-xs text-neutral-500" role="status">Waiting for you to finish signing in with Google in your browser…</p>{/if}
      {#if google}
        <div class="flex flex-col gap-1 border-t border-neutral-800 pt-3 text-xs text-neutral-500">
          <p>Connected as {google.displayName ?? 'unknown account'}</p>
          <p>Scopes: {google.scopes.join(', ')}</p>
        </div>
      {/if}
      {#if connections.isError}
        <p class="text-xs text-red-400" role="alert">{errorMessage(connections.error, 'Could not load connections.')}</p>
        <button type="button" class="self-start text-xs text-neutral-400 hover:text-neutral-200" onclick={() => connections.refetch()}>Try again</button>
      {/if}
    </div>
  </div>
</div>
