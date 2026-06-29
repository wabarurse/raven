import { useLocalSearchParams, useRouter } from 'expo-router'
import { ErrorBoundary } from 'react-error-boundary'
import { ActivityIndicator, ScrollView, StyleSheet, Text, TextInput, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { HabitHeatmap } from '@/components/HabitHeatmap'
import { LinkPicker } from '@/components/LinkPicker'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useDeleteHabit, useHabit, useUpdateHabit } from '@/hooks/useHabits'
import { useState } from 'react'

const DAY_LABELS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']

function HabitDetailContent() {
  const { id } = useLocalSearchParams<{ id: string }>()
  const router = useRouter()
  const { data: habit, isLoading } = useHabit(id)
  const updateHabit = useUpdateHabit()
  const deleteHabit = useDeleteHabit()
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)

  function handleDelete() {
    if (!id) return
    deleteHabit.mutate(id, { onSuccess: () => router.back() })
  }

  function toggleTargetDay(day: number) {
    if (!habit) return
    const current = new Set(habit.targetDays)
    if (current.has(day)) {
      current.delete(day)
    } else {
      current.add(day)
    }
    updateHabit.mutate({ id, body: { target_days: Array.from(current).sort() } })
  }

  if (isLoading) {
    return (
      <View style={styles.center}>
        <ActivityIndicator color="#737373" />
      </View>
    )
  }

  if (!habit) return null

  return (
    <SafeAreaView style={styles.container} edges={['bottom']}>
      <View style={styles.toolbar}>
        <TouchableOpacity onPress={() => setLinkPickerOpen(true)} style={styles.linkButton}>
          <Text style={styles.linkButtonText}>Link...</Text>
        </TouchableOpacity>
        <TouchableOpacity
          onPress={handleDelete}
          disabled={deleteHabit.isPending}
          style={styles.deleteButton}
        >
          <Text style={styles.deleteButtonText}>Delete</Text>
        </TouchableOpacity>
      </View>

      {linkPickerOpen && id && (
        <LinkPicker entityType="habit" entityId={id} onClose={() => setLinkPickerOpen(false)} />
      )}

      <ScrollView contentContainerStyle={styles.content}>
        <TextInput
          style={styles.nameInput}
          value={habit.name}
          onChangeText={(value) => updateHabit.mutate({ id, body: { name: value } })}
          placeholder="Habit name"
          placeholderTextColor="#525252"
        />

        <View style={styles.field}>
          <Text style={styles.fieldLabel}>Target days</Text>
          <View style={styles.dayRow}>
            {DAY_LABELS.map((label, day) => (
              <TouchableOpacity
                key={day}
                onPress={() => toggleTargetDay(day)}
                style={[styles.dayChip, habit.targetDays.includes(day) && styles.dayChipActive]}
              >
                <Text
                  style={[styles.dayChipText, habit.targetDays.includes(day) && styles.dayChipTextActive]}
                >
                  {label}
                </Text>
              </TouchableOpacity>
            ))}
          </View>
        </View>

        <View style={styles.field}>
          <Text style={styles.fieldLabel}>
            {habit.currentStreak > 0 ? `🔥 ${habit.currentStreak} day streak` : 'No current streak'}
          </Text>
          <HabitHeatmap habitId={id} />
        </View>
      </ScrollView>
    </SafeAreaView>
  )
}

export default function HabitDetailScreen() {
  return (
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
      <HabitDetailContent />
    </ErrorBoundary>
  )
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0a0a0a' },
  center: { flex: 1, alignItems: 'center', justifyContent: 'center', backgroundColor: '#0a0a0a' },
  toolbar: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 12,
    paddingVertical: 8,
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
    gap: 8,
  },
  linkButton: {
    paddingHorizontal: 10,
    paddingVertical: 4,
    borderRadius: 8,
    backgroundColor: '#262626',
    marginLeft: 'auto',
  },
  linkButtonText: { fontSize: 12, color: '#d4d4d4', fontWeight: '500' },
  deleteButton: {
    paddingHorizontal: 10,
    paddingVertical: 4,
    borderRadius: 8,
    backgroundColor: '#1a0000',
  },
  deleteButtonText: { fontSize: 12, color: '#f87171' },
  content: { padding: 16, gap: 20 },
  nameInput: { fontSize: 20, fontWeight: '600', color: '#e5e5e5' },
  field: { gap: 8 },
  fieldLabel: { fontSize: 12, color: '#737373', textTransform: 'uppercase', letterSpacing: 0.5 },
  dayRow: { flexDirection: 'row', gap: 6 },
  dayChip: {
    paddingHorizontal: 8,
    paddingVertical: 6,
    borderRadius: 8,
    backgroundColor: '#262626',
  },
  dayChipActive: { backgroundColor: '#e5e5e5' },
  dayChipText: { fontSize: 12, color: '#a3a3a3' },
  dayChipTextActive: { color: '#0a0a0a', fontWeight: '600' },
})
