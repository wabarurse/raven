import { X, FileText, PenLine, CheckSquare, Calendar, Repeat } from 'lucide-react'
import type { LucideIcon } from 'lucide-react'
import { useSearchableEntities, labelFor } from '../../hooks/useSearchableEntities'
import { useLinksForEntity, useDeleteLink } from '../../hooks/useLinks'
import type { EntityType } from '../../lib/api/types'

const ENTITY_ICON: Record<EntityType, LucideIcon> = {
  note: FileText,
  hnote: PenLine,
  todo: CheckSquare,
  event: Calendar,
  habit: Repeat,
  file: FileText,
  email: FileText,
}

type Props = {
  noteId: string
  onNavigateToNote: (id: string) => void
}

/**
 * Inline list of the current note's links, shown in the note header. Rendered
 * as subtle text links (icon + label) — clicking a note link navigates, and
 * each link can be removed on hover.
 */
export function NoteLinksHeader({ noteId, onNavigateToNote }: Props) {
  const searchable = useSearchableEntities()
  const { data: links = [] } = useLinksForEntity('note', noteId)
  const deleteLink = useDeleteLink()

  if (links.length === 0) return null

  return (
    <div className="flex min-w-0 flex-wrap items-center gap-x-3 gap-y-1">
      {links.map((link) => {
        const otherType = link.entityAId === noteId ? link.entityBType : link.entityAType
        const otherId = link.entityAId === noteId ? link.entityBId : link.entityAId
        const Icon = ENTITY_ICON[otherType] ?? FileText
        const label = labelFor(searchable, otherType, otherId)
        const isNote = otherType === 'note'
        return (
          <span key={link.id} className="group/link inline-flex max-w-[200px] items-center gap-1">
            <Icon size={11} className="shrink-0 text-neutral-600" />
            <button
              onClick={() => isNote && onNavigateToNote(otherId)}
              disabled={!isNote}
              title={isNote ? `Open ${label}` : label}
              className={`truncate text-xs text-neutral-400 ${
                isNote ? 'cursor-pointer hover:text-neutral-100 hover:underline' : 'cursor-default'
              }`}
            >
              {label}
            </button>
            <button
              onClick={() => deleteLink.mutate(link.id)}
              title="Remove link"
              className="shrink-0 rounded p-0.5 text-neutral-700 opacity-0 transition group-hover/link:opacity-100 hover:text-red-400"
            >
              <X size={11} />
            </button>
          </span>
        )
      })}
    </div>
  )
}
