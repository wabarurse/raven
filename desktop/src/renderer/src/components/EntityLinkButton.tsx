import { useState } from 'react'
import { Link2 } from 'lucide-react'
import type { EntityType } from '../lib/api/types'
import { LinkPicker } from './LinkPicker'

type Props = {
  entityType: EntityType
  entityId: string
}

/** Link action shared by entity rows in the feature sidebar. */
export function EntityLinkButton({ entityType, entityId }: Props) {
  const [open, setOpen] = useState(false)

  return (
    <>
      <button
        type="button"
        onClick={(event) => {
          event.stopPropagation()
          setOpen(true)
        }}
        title={`Link ${entityType}`}
        aria-label={`Link ${entityType}`}
        className="rounded p-0.5 text-neutral-500 transition-colors hover:text-blue-400"
      >
        <Link2 size={14} />
      </button>
      {open && (
        <LinkPicker entityType={entityType} entityId={entityId} onClose={() => setOpen(false)} />
      )}
    </>
  )
}
