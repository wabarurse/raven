import { useHabits, useCreateHabit, useUpdateHabit, useDeleteHabit } from '../../hooks/useHabits'
import { EntityListItem } from '../../components/EntityListItem'
import { EntityLinkButton } from '../../components/EntityLinkButton'
import type { Habit } from '../../lib/api/types'

type Props = {
  selectedHabitId: string | undefined
  onSelect: (id: string) => void
}

export function HabitsList({ selectedHabitId, onSelect }: Props) {
  const { data: habits = [] } = useHabits()
  const createHabit = useCreateHabit()
  const updateHabit = useUpdateHabit()
  const deleteHabit = useDeleteHabit()

  function handleCreate() {
    createHabit.mutate({ name: 'New habit' }, { onSuccess: (habit: Habit) => onSelect(habit.id) })
  }

  return (
    <div
      className="flex h-full w-full flex-col"
    >
      <div className="flex items-center justify-between border-b border-neutral-800 px-3 py-3">
        <span className="text-xs font-semibold uppercase tracking-wider text-neutral-500">
          Habits
        </span>
        <button
          onClick={handleCreate}
          disabled={createHabit.isPending}
          className="rounded-md bg-neutral-800 px-2 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors disabled:opacity-50"
        >
          + New
        </button>
      </div>

      <div className="flex-1 overflow-y-auto">
        {habits.length === 0 && (
          <p className="px-4 py-6 text-center text-xs text-neutral-600">No habits yet</p>
        )}
        {habits.map((habit) => (
          <EntityListItem
            key={habit.id}
            title={habit.name || 'Untitled habit'}
            subtitle={habit.currentStreak > 0 ? `🔥 ${habit.currentStreak} day streak` : 'No streak'}
            selected={selectedHabitId === habit.id}
            onSelect={() => onSelect(habit.id)}
            actions={
              <>
                <EntityLinkButton entityType="habit" entityId={habit.id} />
                <button
                  onClick={(e) => {
                    e.stopPropagation()
                    updateHabit.mutate({ id: habit.id, body: { is_pinned: !habit.isPinned } })
                  }}
                  title={habit.isPinned ? 'Unpin' : 'Pin'}
                  className="rounded p-0.5 text-neutral-500 hover:text-yellow-400 transition-colors"
                >
                  {habit.isPinned ? '📌' : '🖈'}
                </button>
                <button
                  onClick={(e) => {
                    e.stopPropagation()
                    deleteHabit.mutate(habit.id)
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
