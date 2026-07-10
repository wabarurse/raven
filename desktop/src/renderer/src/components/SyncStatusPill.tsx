import { useSyncStatus } from '@notes-engine'

/**
 * Subtle, non-blocking sync indicator. Reserves its row height so the sidebar
 * doesn't jump, and only shows text while a pull/push is actually in flight —
 * never an obstructive spinner over the data.
 */
export function SyncStatusPill() {
  const status = useSyncStatus()
  const label =
    status === 'pulling' ? 'Pulling from cloud…' : status === 'pushing' ? 'Pushing to cloud…' : ''

  return (
    <div className="h-6 px-3 pb-2 text-xs text-neutral-500">
      {label && (
        <span className="inline-flex items-center gap-1.5">
          <span className="h-1.5 w-1.5 animate-pulse rounded-full bg-neutral-500" />
          {label}
        </span>
      )}
    </div>
  )
}
