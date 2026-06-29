import { useState } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { EventsList } from './EventsList'
import { ScreenErrorFallback } from '../../components/ScreenErrorFallback'
import { LinkPicker } from '../../components/LinkPicker'
import { useEvents, useUpdateEvent, useDeleteEvent } from '../../hooks/useEvents'

// <input type="datetime-local"> needs "YYYY-MM-DDTHH:mm" in local time, with
// no timezone suffix — the input itself has no timezone concept.
function toDatetimeLocalValue(iso: string): string {
  const d = new Date(iso)
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`
}

export function EventScreen() {
  const [selectedEventId, setSelectedEventId] = useState<string | undefined>(undefined)
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)
  const { data: events = [] } = useEvents()
  const updateEvent = useUpdateEvent()
  const deleteEvent = useDeleteEvent()

  const selectedEvent = events.find((e) => e.id === selectedEventId)

  return (
    <div className="flex h-full overflow-hidden">
      <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
        <EventsList selectedEventId={selectedEventId} onSelect={setSelectedEventId} />
      </ErrorBoundary>

      <div className="flex flex-1 flex-col overflow-hidden">
        {selectedEvent ? (
          <>
            <div className="flex items-center justify-end gap-2 border-b border-neutral-800 px-4 py-2 shrink-0">
              <button
                onClick={() => setLinkPickerOpen(true)}
                className="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors"
              >
                Link...
              </button>
              <button
                onClick={() => {
                  deleteEvent.mutate(selectedEvent.id)
                  setSelectedEventId(undefined)
                }}
                className="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-red-900/40 hover:text-red-300 transition-colors"
              >
                Delete
              </button>
            </div>
            {linkPickerOpen && (
              <LinkPicker
                entityType="event"
                entityId={selectedEvent.id}
                onClose={() => setLinkPickerOpen(false)}
              />
            )}

            <div className="flex-1 overflow-y-auto">
              <div className="mx-auto flex max-w-xl flex-col gap-4 px-10 py-10">
                <input
                  value={selectedEvent.name}
                  onChange={(e) =>
                    updateEvent.mutate({ id: selectedEvent.id, body: { name: e.target.value } })
                  }
                  className="w-full bg-transparent text-xl font-medium text-neutral-100 outline-none"
                  placeholder="Event name"
                />

                <label className="flex items-center gap-2 text-sm text-neutral-400">
                  Start
                  <input
                    type="datetime-local"
                    value={toDatetimeLocalValue(selectedEvent.startDate)}
                    onChange={(e) => {
                      if (!e.target.value) return
                      updateEvent.mutate({
                        id: selectedEvent.id,
                        body: { start_date: new Date(e.target.value).toISOString() },
                      })
                    }}
                    className="rounded-md border border-neutral-800 bg-neutral-900 px-2 py-1 text-sm text-neutral-200 outline-none"
                  />
                </label>

                <label className="flex items-center gap-2 text-sm text-neutral-400">
                  End
                  <input
                    type="datetime-local"
                    value={selectedEvent.endDate ? toDatetimeLocalValue(selectedEvent.endDate) : ''}
                    onChange={(e) =>
                      updateEvent.mutate({
                        id: selectedEvent.id,
                        body: {
                          end_date: e.target.value ? new Date(e.target.value).toISOString() : null,
                        },
                      })
                    }
                    className="rounded-md border border-neutral-800 bg-neutral-900 px-2 py-1 text-sm text-neutral-200 outline-none"
                  />
                </label>

                <label className="flex items-center gap-2 text-sm text-neutral-400">
                  <input
                    type="checkbox"
                    checked={selectedEvent.isAllDay}
                    onChange={(e) =>
                      updateEvent.mutate({
                        id: selectedEvent.id,
                        body: { is_all_day: e.target.checked },
                      })
                    }
                  />
                  All day
                </label>
              </div>
            </div>
          </>
        ) : (
          <div className="flex flex-1 items-center justify-center">
            <p className="text-sm text-neutral-600">Select an event or create one</p>
          </div>
        )}
      </div>
    </div>
  )
}
