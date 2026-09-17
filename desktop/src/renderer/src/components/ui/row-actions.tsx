import { Fragment } from 'react'
import { MoreHorizontal } from 'lucide-react'
import { DropdownMenu, DropdownMenuTrigger, DropdownMenuContent, DropdownMenuItem, DropdownMenuSeparator } from './dropdown-menu'

export type RowAction = {
  label: string
  icon?: React.ReactNode
  onSelect: () => void
  variant?: 'default' | 'destructive'
  /** Draw a divider above this item (groups destructive actions off on their own). */
  separatorBefore?: boolean
}

/**
 * The "…" overflow menu at the end of a sidebar row — notes, attachments, anything
 * else that lists named things. Hidden until the row is hovered or the trigger takes
 * focus (`.knowledge-file-more`), so the list stays quiet at rest.
 */
export function RowActions({ name, actions, className = '' }: { name: string; actions: RowAction[]; className?: string }) {
  if (!actions.length) return null
  return <DropdownMenu>
    <DropdownMenuTrigger className={('knowledge-icon knowledge-file-more ' + className).trim()} aria-label={'Actions for ' + name} title={'Actions for ' + name}><MoreHorizontal size={14} /></DropdownMenuTrigger>
    <DropdownMenuContent>
      {actions.map(action => <Fragment key={action.label}>
        {action.separatorBefore && <DropdownMenuSeparator />}
        <DropdownMenuItem variant={action.variant} onSelect={action.onSelect}>{action.icon}{action.label}</DropdownMenuItem>
      </Fragment>)}
    </DropdownMenuContent>
  </DropdownMenu>
}
