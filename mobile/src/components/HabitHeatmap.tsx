import { ScrollView, StyleSheet, TouchableOpacity, View } from 'react-native'
import { useCreateHabitEntry, useDeleteHabitEntry, useHabitEntries } from '@/hooks/useHabits'

const WEEKS_OF_HISTORY = 16
const CELL_SIZE = 12
const CELL_MARGIN = 3

function toDateKey(d: Date): string {
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`
}

// Builds WEEKS_OF_HISTORY columns of 7 day-keys each (oldest week first),
// aligned so each column starts on a Sunday — same layout react-activity-calendar
// uses on desktop.
function buildWeeks(): string[][] {
  const today = new Date()
  const totalDays = WEEKS_OF_HISTORY * 7
  const start = new Date(today)
  start.setDate(start.getDate() - totalDays + 1 - today.getDay())

  const weeks: string[][] = []
  for (let w = 0; w < WEEKS_OF_HISTORY; w++) {
    const week: string[] = []
    for (let d = 0; d < 7; d++) {
      const day = new Date(start)
      day.setDate(day.getDate() + w * 7 + d)
      week.push(toDateKey(day))
    }
    weeks.push(week)
  }
  return weeks
}

export function HabitHeatmap({ habitId }: { habitId: string }) {
  const { data: entries = [] } = useHabitEntries(habitId)
  const createEntry = useCreateHabitEntry(habitId)
  const deleteEntry = useDeleteHabitEntry(habitId)

  const loggedDates = new Set(entries.map((e) => e.loggedDate))
  const weeks = buildWeeks()
  const todayKey = toDateKey(new Date())

  function toggleDay(date: string) {
    if (date > todayKey) return
    if (loggedDates.has(date)) {
      deleteEntry.mutate(date)
    } else {
      createEntry.mutate(date)
    }
  }

  return (
    <ScrollView horizontal showsHorizontalScrollIndicator={false}>
      <View style={styles.grid}>
        {weeks.map((week, i) => (
          <View key={i} style={styles.column}>
            {week.map((date) => (
              <TouchableOpacity
                key={date}
                disabled={date > todayKey}
                onPress={() => toggleDay(date)}
                style={[
                  styles.cell,
                  loggedDates.has(date) ? styles.cellLogged : styles.cellEmpty,
                  date > todayKey && styles.cellFuture,
                ]}
              />
            ))}
          </View>
        ))}
      </View>
    </ScrollView>
  )
}

const styles = StyleSheet.create({
  grid: { flexDirection: 'row' },
  column: { flexDirection: 'column' },
  cell: {
    width: CELL_SIZE,
    height: CELL_SIZE,
    margin: CELL_MARGIN / 2,
    borderRadius: 2,
  },
  cellEmpty: { backgroundColor: '#262626' },
  cellLogged: { backgroundColor: '#16a34a' },
  cellFuture: { opacity: 0.3 },
})
