import { BASE_URL } from '../../lib/api/client'
import { useConnections, useDeleteConnection } from '../../hooks/useConnections'

export function SettingsScreen() {
  const { data: connections = [] } = useConnections()
  const deleteConnection = useDeleteConnection()

  const google = connections.find((c) => c.application === 'google')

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
                onClick={() => window.open(`${BASE_URL}/api/connections/google/start`)}
                className="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors"
              >
                Connect
              </button>
            )}
          </div>

          {google && (
            <div className="flex flex-col gap-1 border-t border-neutral-800 pt-3 text-xs text-neutral-500">
              <p>Connected as {google.displayName ?? 'unknown account'}</p>
              <p>Scopes: {google.scopes.join(', ')}</p>
            </div>
          )}
        </div>
      </div>
    </div>
  )
}
