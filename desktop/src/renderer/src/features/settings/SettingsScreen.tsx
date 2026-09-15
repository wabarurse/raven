import { useEffect, useState, type FormEvent } from 'react'
import { BASE_URL } from '../../lib/api/client'
import type { ApiError } from '../../lib/api/types'
import {
  CONNECT_POLL_TIMEOUT_MS,
  useConnections,
  useConnectLinear,
  useDeleteConnection,
  type ConnectionWait,
} from '../../hooks/useConnections'

export function SettingsScreen() {
  // WAB-179: while a Google consent flow is in progress in the browser, poll the
  // connections list so this page flips to Connected on its own.
  const [wait, setWait] = useState<ConnectionWait | null>(null)
  const { data: connections = [] } = useConnections(wait)
  const deleteConnection = useDeleteConnection()

  const google = connections.find((c) => c.application === 'google')
  // WAB-217: any number of Linear accounts, one per workspace + user.
  const linearAccounts = connections.filter((c) => c.application === 'linear')
  const connectLinear = useConnectLinear()
  const [linearKey, setLinearKey] = useState('')
  const [linearError, setLinearError] = useState<string | null>(null)

  // Stop waiting once the row is there (so a later Disconnect does not restart
  // polling) or when the backend's OAuth state would have expired anyway.
  useEffect(() => {
    if (!wait) return
    if (google) {
      setWait(null)
      return
    }
    const remaining = wait.startedAt + CONNECT_POLL_TIMEOUT_MS - Date.now()
    const timer = window.setTimeout(() => setWait(null), Math.max(0, remaining))
    return () => window.clearTimeout(timer)
  }, [wait, google])

  const submitLinear = (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault()
    const apiKey = linearKey.trim()
    if (!apiKey || connectLinear.isPending) return
    setLinearError(null)
    connectLinear.mutate(apiKey, {
      onSuccess: () => setLinearKey(''),
      onError: (err) => setLinearError((err as Partial<ApiError>)?.message ?? 'Could not connect this Linear account'),
    })
  }

  const connectGoogle = () => {
    setWait({ application: 'google', startedAt: Date.now() })
    // Opens in the system browser (main-process window-open handler).
    window.open(`${BASE_URL}/api/connections/google/start`)
  }

  return (
    <div className="flex-1 overflow-y-auto">
      <div className="mx-auto flex max-w-xl flex-col gap-6 px-10 py-10">
        <h1 className="text-xl font-medium text-neutral-100">Settings</h1>

        <div className="flex flex-col gap-3 rounded-lg border border-neutral-800 bg-neutral-900 p-4">
          <div className="flex items-center justify-between">
            <div>
              <p className="text-sm font-medium text-neutral-200">Google</p>
              <p className="text-xs text-neutral-500">Calendar + Tasks sync</p>
            </div>

            {google ? (
              <button
                onClick={() => deleteConnection.mutate(google.id)}
                className="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-red-900/40 hover:text-red-300 transition-colors"
              >
                Disconnect
              </button>
            ) : (
              <button
                onClick={connectGoogle}
                className="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors"
              >
                Connect
              </button>
            )}
          </div>

          {!google && wait && (
            <p className="text-xs text-neutral-500" role="status">
              Waiting for you to finish signing in with Google in your browser…
            </p>
          )}

          {google && (
            <div className="flex flex-col gap-1 border-t border-neutral-800 pt-3 text-xs text-neutral-500">
              <p>Connected as {google.displayName ?? 'unknown account'}</p>
              <p>Scopes: {google.scopes.join(', ')}</p>
            </div>
          )}
        </div>

        <section
          aria-labelledby="settings-linear"
          className="flex flex-col gap-3 rounded-lg border border-neutral-800 bg-neutral-900 p-4"
        >
          <div>
            <p id="settings-linear" className="text-sm font-medium text-neutral-200">
              Linear
            </p>
            <p className="text-xs text-neutral-500">
              Issue links pasted into notes show the ticket title. Connect one account per workspace.
            </p>
          </div>

          {linearAccounts.length === 0 ? (
            <p className="text-xs text-neutral-500">No Linear accounts connected.</p>
          ) : (
            <ul className="flex flex-col divide-y divide-neutral-800 border-y border-neutral-800" aria-label="Linear accounts">
              {linearAccounts.map((account) => (
                <li key={account.id} className="flex items-center justify-between gap-3 py-2">
                  <div className="min-w-0 text-xs">
                    <p className="truncate text-neutral-200">{account.displayName ?? 'unknown account'}</p>
                    <p className="truncate text-neutral-500">
                      {account.workspace ? `linear.app/${account.workspace}` : 'unknown workspace'}
                    </p>
                  </div>
                  <button
                    onClick={() => deleteConnection.mutate(account.id)}
                    aria-label={`Disconnect ${account.displayName ?? 'Linear account'}${account.workspace ? ` (${account.workspace})` : ''}`}
                    className="shrink-0 rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-red-900/40 hover:text-red-300 transition-colors"
                  >
                    Disconnect
                  </button>
                </li>
              ))}
            </ul>
          )}

          <form onSubmit={submitLinear} className="flex flex-col gap-2">
            <label htmlFor="linear-api-key" className="text-xs text-neutral-400">
              {linearAccounts.length === 0 ? 'Personal API key' : 'Add another account with its personal API key'}
            </label>
            <div className="flex items-center gap-2">
              <input
                id="linear-api-key"
                type="password"
                autoComplete="off"
                spellCheck={false}
                placeholder="lin_api_…"
                value={linearKey}
                onChange={(e) => {
                  setLinearKey(e.target.value)
                  if (linearError) setLinearError(null)
                }}
                className="min-w-0 flex-1 rounded-md border border-neutral-800 bg-neutral-950 px-2.5 py-1 text-xs text-neutral-200 placeholder:text-neutral-600 focus:border-neutral-600 focus:outline-none"
              />
              <button
                type="submit"
                disabled={!linearKey.trim() || connectLinear.isPending}
                className="shrink-0 rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors disabled:cursor-not-allowed disabled:opacity-50"
              >
                {connectLinear.isPending ? 'Connecting…' : 'Connect Linear'}
              </button>
            </div>
            <p className="text-[11px] text-neutral-600">
              Linear › Settings › Security &amp; access › Personal API keys. The key is stored encrypted on your server.
            </p>
            {linearError && (
              <p role="alert" className="text-xs text-red-400">
                {linearError}
              </p>
            )}
          </form>
        </section>
      </div>
    </div>
  )
}
