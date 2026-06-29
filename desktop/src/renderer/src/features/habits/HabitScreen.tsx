import { useState } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { HabitsList } from './HabitsList'
import { HabitHeatmap } from './HabitHeatmap'
import { ScreenErrorFallback } from '../../components/ScreenErrorFallback'
import { LinkPicker } from '../../components/LinkPicker'
import { useHabits, useUpdateHabit, useDeleteHabit } from '../../hooks/useHabits'

const DAY_LABELS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']

export function HabitScreen() {
  const [selectedHabitId, setSelectedHabitId] = useState<string | undefined>(undefined)
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)
  const { data: habits = [] } = useHabits()
  const updateHabit = useUpdateHabit()
  const deleteHabit = useDeleteHabit()

  const selectedHabit = habits.find((h) => h.id === selectedHabitId)

  function toggleTargetDay(day: number) {
    if (!selectedHabit) return
    const current = new Set(selectedHabit.targetDays)
    if (current.has(day)) {
      current.delete(day)
    } else {
      current.add(day)
    }
    updateHabit.mutate({
      id: selectedHabit.id,
      body: { target_days: Array.from(current).sort() },
    })
  }

  return (
    <div className="flex h-full overflow-hidden">
      <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
        <HabitsList selectedHabitId={selectedHabitId} onSelect={setSelectedHabitId} />
      </ErrorBoundary>

      <div className="flex flex-1 flex-col overflow-hidden">
        {selectedHabit ? (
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
                  deleteHabit.mutate(selectedHabit.id)
                  setSelectedHabitId(undefined)
                }}
                className="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-red-900/40 hover:text-red-300 transition-colors"
              >
                Delete
              </button>
            </div>
            {linkPickerOpen && (
              <LinkPicker
                entityType="habit"
                entityId={selectedHabit.id}
                onClose={() => setLinkPickerOpen(false)}
              />
            )}

            <div className="flex-1 overflow-y-auto">
              <div className="mx-auto flex max-w-xl flex-col gap-5 px-10 py-10">
                <input
                  value={selectedHabit.name}
                  onChange={(e) =>
                    updateHabit.mutate({ id: selectedHabit.id, body: { name: e.target.value } })
                  }
                  className="w-full bg-transparent text-xl font-medium text-neutral-100 outline-none"
                  placeholder="Habit name"
                />

                <div>
                  <p className="mb-2 text-xs font-semibold uppercase tracking-wider text-neutral-500">
                    Target days
                  </p>
                  <div className="flex gap-1.5">
                    {DAY_LABELS.map((label, day) => (
                      <button
                        key={day}
                        onClick={() => toggleTargetDay(day)}
                        className={`rounded-md px-2 py-1 text-xs transition-colors ${
                          selectedHabit.targetDays.includes(day)
                            ? 'bg-neutral-200 text-neutral-900'
                            : 'bg-neutral-800 text-neutral-400 hover:bg-neutral-700'
                        }`}
                      >
                        {label}
                      </button>
                    ))}
                  </div>
                </div>

                <div>
                  <p className="mb-2 text-xs font-semibold uppercase tracking-wider text-neutral-500">
                    {selectedHabit.currentStreak > 0
                      ? `🔥 ${selectedHabit.currentStreak} day streak`
                      : 'No current streak'}
                  </p>
                  <HabitHeatmap habitId={selectedHabit.id} />
                </div>
              </div>
            </div>
          </>
        ) : (
          <div className="flex flex-1 items-center justify-center">
            <p className="text-sm text-neutral-600">Select a habit or create one</p>
          </div>
        )}
      </div>
    </div>
  )
}
