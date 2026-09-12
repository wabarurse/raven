import { syncNow, useSyncStatus } from '@notes-engine'
import { Cloud, CloudOff, RefreshCw } from 'lucide-react'

/**
 * Subtle, non-blocking sync indicator. Reserves its row height so the sidebar
 * doesn't jump, and only shows text while a pull/push is actually in flight —
 * never an obstructive spinner over the data.
 */
export function SyncStatusPill({ compact = false }: { compact?: boolean }) {
  const status = useSyncStatus()
  const busy = status === 'pulling' || status === 'pushing'
  const label = busy ? 'Syncing…' : status === 'error' ? 'Saved locally · Retry sync' : status === 'pending' ? 'Waiting to sync' : 'Synced'
  const Icon = busy ? RefreshCw : status === 'error' ? CloudOff : Cloud
  return <button type="button" aria-label={busy ? 'Syncing notes' : 'Sync now'} title={label} disabled={busy} onClick={() => void syncNow()}
    className={compact ? 'knowledge-sync' : 'flex items-center gap-1.5 px-3 py-1 text-xs text-neutral-400'}>
    <Icon size={14} className={busy ? 'animate-spin' : ''} /><span role="status">{label}</span>
  </button>
}
