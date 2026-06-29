import { cloneElement } from 'react'
import { ActivityCalendar, type Activity, type BlockElement } from 'react-activity-calendar'
import { useCreateHabitEntry, useDeleteHabitEntry, useHabitEntries } from '../../hooks/useHabits'

const WEEKS_OF_HISTORY = 16

function toDateKey(d: Date): string {
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`
}

function buildActivityData(loggedDates: Set<string>): Activity[] {
  const today = new Date()
  const days: Activity[] = []
  for (let i = WEEKS_OF_HISTORY * 7 - 1; i >= 0; i--) {
    const d = new Date(today)
    d.setDate(d.getDate() - i)
    const key = toDateKey(d)
    days.push({ date: key, count: loggedDates.has(key) ? 1 : 0, level: loggedDates.has(key) ? 1 : 0 })
  }
  return days
}

export function HabitHeatmap({ habitId }: { habitId: string }) {
  const { data: entries = [] } = useHabitEntries(habitId)
  const createEntry = useCreateHabitEntry(habitId)
  const deleteEntry = useDeleteHabitEntry(habitId)

  const loggedDates = new Set(entries.map((e) => e.loggedDate))
  const data = buildActivityData(loggedDates)

  function toggleDay(date: string) {
    if (loggedDates.has(date)) {
      deleteEntry.mutate(date)
    } else {
      createEntry.mutate(date)
    }
  }

  return (
    <ActivityCalendar
      data={data}
      blockSize={12}
      blockMargin={3}
      colorScheme="dark"
      showTotalCount={false}
      renderBlock={(block: BlockElement, activity: Activity) =>
        cloneElement(block, {
          onClick: () => toggleDay(activity.date),
          style: { cursor: 'pointer' },
        })
      }
    />
  )
}
