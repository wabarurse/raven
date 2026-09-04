import { useEvents, useCreateEvent, useUpdateEvent, useDeleteEvent } from '../../hooks/useEvents'
import { EntityListItem } from '../../components/EntityListItem'
import { EntityLinkButton } from '../../components/EntityLinkButton'
import { formatDate } from '../../lib/format'
import type { Event } from '../../lib/api/types'

type Props = {
  selectedEventId: string | undefined
  onSelect: (id: string) => void
}

export function EventsList({ selectedEventId, onSelect }: Props) {
  const { data: events = [] } = useEvents()
  const createEvent = useCreateEvent()
  const updateEvent = useUpdateEvent()
  const deleteEvent = useDeleteEvent()

  function handleCreate() {
    createEvent.mutate(
      { name: 'New event', start_date: new Date().toISOString() },
      { onSuccess: (event: Event) => onSelect(event.id) },
    )
  }

  return (
    <div
      className="flex h-full w-full flex-col"
    >
      <div className="flex items-center justify-between border-b border-neutral-800 px-3 py-3">
        <span className="text-xs font-semibold uppercase tracking-wider text-neutral-500">
          Events
        </span>
        <button
          onClick={handleCreate}
          disabled={createEvent.isPending}
          className="rounded-md bg-neutral-800 px-2 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors disabled:opacity-50"
        >
          + New
        </button>
      </div>

      <div className="flex-1 overflow-y-auto">
        {events.length === 0 && (
          <p className="px-4 py-6 text-center text-xs text-neutral-600">No events yet</p>
        )}
        {events.map((event) => (
          <EntityListItem
            key={event.id}
            title={event.name || 'Untitled event'}
            subtitle={
              event.endDate
                ? `${formatDate(event.startDate)} - ${formatDate(event.endDate)}`
                : formatDate(event.startDate)
            }
            selected={selectedEventId === event.id}
            onSelect={() => onSelect(event.id)}
            actions={
              <>
                <EntityLinkButton entityType="event" entityId={event.id} />
                <button
                  onClick={(e) => {
                    e.stopPropagation()
                    updateEvent.mutate({ id: event.id, body: { is_pinned: !event.isPinned } })
                  }}
                  title={event.isPinned ? 'Unpin' : 'Pin'}
                  className="rounded p-0.5 text-neutral-500 hover:text-yellow-400 transition-colors"
                >
                  {event.isPinned ? '📌' : '🖈'}
                </button>
                <button
                  onClick={(e) => {
                    e.stopPropagation()
                    deleteEvent.mutate(event.id)
                  }}
                  title="Delete"
                  className="rounded p-0.5 text-neutral-500 hover:text-red-400 transition-colors"
                >
                  ×
                </button>
              </>
            }
          />
        ))}
      </div>
    </div>
  )
}
