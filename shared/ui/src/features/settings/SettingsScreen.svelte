<script lang="ts">
  // Settings in the workspace layout: a section list like the file explorer,
  // Obsidian-style rows (name + description ⟷ control).
  //  - Server: which TwoZero API this device talks to (build default from
  //    desktop/.env, overridable here; applied by reloading the app).
  //  - Connections: Google (WAB-179 — Connect opens the consent page in the
  //    browser and polls /api/connections until the row appears; the
  //    twozero://connected/google deep link also lands here).
  //    WAB-230: no Linear login; Linear issue links still work.
  //  - Refine (WAB-248): the Anthropic API key the ✦ Refine button uses —
  //    save, check, remove. Only in apps that refine (desktop).
  import { Link2, Server, Sparkles } from '@lucide/svelte'
  import SyncStatus from '../../components/SyncStatus.svelte'
  import { apiBaseUrl, apiBaseUrlPinned, BUILD_API_URL, parseServerUrl, saveServerUrl } from '../../lib/config'
  import { CONNECT_POLL_TIMEOUT_MS, deleteConnection, useConnections, type ConnectionWait } from '../../lib/data.svelte'
  import { errorMessage } from '../../lib/query.svelte'
  import { refineManager } from '../../lib/refine.svelte'
  import RefineKeySetting from './RefineKeySetting.svelte'

  type Section = 'server' | 'connections' | 'ai'
  const SECTIONS = [['server', Server, 'Server'], ['connections', Link2, 'Connections'], ...(refineManager() ? [['ai', Sparkles, 'Refine'] as const] : [])] as const
  let section = $state<Section>('connections')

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

  // ── Server ──
  let server = $state(apiBaseUrl())
  let serverNote = $state<{ text: string; error?: boolean } | null>(null)
  let testing = $state(false)

  async function testServer() {
    testing = true
    serverNote = null
    try {
      const url = parseServerUrl(server)
      const res = await fetch(url + '/health')
      serverNote = res.ok ? { text: 'Connected — the server answered.' } : { text: `The server answered ${res.status}.`, error: true }
    } catch (error) {
      serverNote = { text: error instanceof TypeError && !/URL/.test(error.message) ? 'Could not reach that server.' : errorMessage(error, 'Could not reach that server.'), error: true }
    } finally {
      testing = false
    }
  }

  function saveServer(url: string | null) {
    try {
      saveServerUrl(url === null ? null : parseServerUrl(url))
      // The sync engine is configured once at startup; restart the renderer.
      window.location.reload()
    } catch (error) {
      serverNote = { text: errorMessage(error, 'Enter a full address, e.g. https://api.example.com'), error: true }
    }
  }
</script>

<div class="knowledge-workspace knowledge-theme-dark">
  <aside class="knowledge-files" aria-label="Settings sections">
    <div class="knowledge-file-tabs" data-tauri-drag-region><span class="knowledge-pane-title" data-tauri-drag-region>Settings</span></div>
    <div class="knowledge-file-scroll">
      {#each SECTIONS as [id, Icon, label] (id)}
        <div class="knowledge-file-row {section === id ? 'is-selected' : ''}" style="padding-left: 12px">
          <button type="button" class="knowledge-file-name" aria-current={section === id ? 'page' : undefined} onclick={() => (section = id)}><Icon size={14} /><span>{label}</span></button>
        </div>
      {/each}
    </div>
    <div class="knowledge-vault"><span>twozerov2</span><SyncStatus compact /></div>
  </aside>
  <div class="knowledge-main">
    <div class="knowledge-tab-bar" data-tauri-drag-region>
      <div class="knowledge-tabs" role="tablist" aria-label="Settings">
        <div class="knowledge-tab is-active"><button type="button" role="tab" aria-selected="true"><span>Settings</span></button></div>
      </div>
      <div class="knowledge-tab-space" data-tauri-drag-region></div>
    </div>
    <div class="knowledge-settings">
      {#if section === 'connections'}
        <h1>Settings</h1>
        <h2>Connections</h2>
        <div class="knowledge-setting">
          <div class="knowledge-setting-info">
            <div class="knowledge-setting-name">Google</div>
            <div class="knowledge-setting-description">Calendar + Tasks sync</div>
          </div>
          <div class="knowledge-setting-control">
            {#if google}
              <button type="button" class="knowledge-button is-warning" onclick={() => deleteConnection.mutate(google.id)}>Disconnect</button>
            {:else}
              <button type="button" class="knowledge-button is-cta" onclick={connectGoogle}>Connect</button>
            {/if}
          </div>
        </div>
        {#if !google && wait}<p class="knowledge-setting-note" role="status">Waiting for you to finish signing in with Google in your browser…</p>{/if}
        {#if google}
          <div class="knowledge-setting-note">
            <p>Connected as {google.displayName ?? 'unknown account'}</p>
            <p>Scopes: {google.scopes.join(', ')}</p>
          </div>
        {/if}
        {#if connections.isError}
          <p class="knowledge-setting-note is-error" role="alert">{errorMessage(connections.error, 'Could not load connections.')}</p>
          <button type="button" class="knowledge-button" onclick={() => connections.refetch()}>Try again</button>
        {/if}
      {:else if section === 'ai'}
        <h1>Settings</h1>
        <RefineKeySetting />
      {:else}
        <h1>Settings</h1>
        <h2>Server</h2>
        <div class="knowledge-setting">
          <div class="knowledge-setting-info">
            <div class="knowledge-setting-name">TwoZero server</div>
            <div class="knowledge-setting-description">Notes sync with this address. The default comes from the build ({BUILD_API_URL}); a change applies to this device and restarts the app.</div>
          </div>
          <div class="knowledge-setting-control">
            <input type="url" aria-label="Server address" bind:value={server} disabled={apiBaseUrlPinned()} spellcheck="false" />
          </div>
        </div>
        <div class="knowledge-setting">
          <div class="knowledge-setting-info"><div class="knowledge-setting-description">Now using {apiBaseUrl()}</div></div>
          <div class="knowledge-setting-control">
            <button type="button" class="knowledge-button" disabled={testing} onclick={testServer}>{testing ? 'Testing…' : 'Test connection'}</button>
            <button type="button" class="knowledge-button" disabled={apiBaseUrlPinned() || apiBaseUrl() === BUILD_API_URL} onclick={() => saveServer(null)}>Use default</button>
            <button type="button" class="knowledge-button is-cta" disabled={apiBaseUrlPinned()} onclick={() => saveServer(server)}>Save</button>
          </div>
        </div>
        {#if serverNote}<p class="knowledge-setting-note {serverNote.error ? 'is-error' : ''}" role={serverNote.error ? 'alert' : 'status'}>{serverNote.text}</p>{/if}
      {/if}
    </div>
  </div>
</div>
