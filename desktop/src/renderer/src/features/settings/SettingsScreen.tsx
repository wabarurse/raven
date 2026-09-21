import { useEffect, useState } from 'react'
import { BASE_URL } from '../../lib/api/client'
import {
  CONNECT_POLL_TIMEOUT_MS,
  useConnections,
  useDeleteConnection,
  type ConnectionWait,
} from '../../hooks/useConnections'
import { RefineModelSetting } from '../../components/notes/RefineSetup'

export function SettingsScreen() {
  // WAB-179: while a Google consent flow is in progress in the browser, poll the
  // connections list so this page flips to Connected on its own.
  const [wait, setWait] = useState<ConnectionWait | null>(null)
  const { data: connections = [] } = useConnections(wait)
  const deleteConnection = useDeleteConnection()

  const google = connections.find((c) => c.application === 'google')
  // WAB-230: the Linear login (API-key form + account list) was removed from
  // this screen; Linear issue links in notes still work without it.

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

        <h2 className="text-sm font-medium text-neutral-300">Local AI</h2>
        <RefineModelSetting />
      </div>
    </div>
  )
}
