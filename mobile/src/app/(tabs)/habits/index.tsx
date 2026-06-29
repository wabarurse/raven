import { useRouter } from 'expo-router'
import { useCallback } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { FlatList, StyleSheet, Text, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { listScreenStyles } from '@/components/list-screen.styles'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useCreateHabit, useDeleteHabit, useHabits, useUpdateHabit } from '@/hooks/useHabits'
import type { Habit } from '@/lib/api/types'

function HabitRow({
  habit,
  onPress,
  onPin,
  onDelete,
}: {
  habit: Habit
  onPress: () => void
  onPin: () => void
  onDelete: () => void
}) {
  return (
    <TouchableOpacity style={styles.row} onPress={onPress} activeOpacity={0.7}>
      <View style={styles.rowContent}>
        <Text style={styles.rowTitle} numberOfLines={1}>
          {habit.name || 'Untitled habit'}
        </Text>
        <Text style={styles.rowDate}>
          {habit.currentStreak > 0 ? `🔥 ${habit.currentStreak} day streak` : 'No streak'}
        </Text>
      </View>
      <View style={styles.rowActions}>
        <TouchableOpacity onPress={onPin} hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}>
          <Text style={styles.actionIcon}>{habit.isPinned ? '📌' : '🖈'}</Text>
        </TouchableOpacity>
        <TouchableOpacity
          onPress={onDelete}
          hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}
          style={{ marginLeft: 8 }}
        >
          <Text style={styles.deleteIcon}>×</Text>
        </TouchableOpacity>
      </View>
    </TouchableOpacity>
  )
}

function HabitsContent() {
  const router = useRouter()
  const { data: habits = [] } = useHabits()
  const createHabit = useCreateHabit()
  const updateHabit = useUpdateHabit()
  const deleteHabit = useDeleteHabit()

  const handleCreate = useCallback(() => {
    createHabit.mutate(
      { name: 'New habit' },
      { onSuccess: (habit) => router.push(`/habits/${habit.id}`) },
    )
  }, [createHabit, router])

  return (
    <SafeAreaView style={styles.container} edges={['top']}>
      <View style={styles.header}>
        <Text style={styles.headerTitle}>Habits</Text>
        <TouchableOpacity
          style={styles.newButton}
          onPress={handleCreate}
          disabled={createHabit.isPending}
        >
          <Text style={styles.newButtonText}>+ New</Text>
        </TouchableOpacity>
      </View>

      <FlatList
        data={habits}
        keyExtractor={(h) => h.id}
        renderItem={({ item }) => (
          <HabitRow
            habit={item}
            onPress={() => router.push(`/habits/${item.id}`)}
            onPin={() => updateHabit.mutate({ id: item.id, body: { is_pinned: !item.isPinned } })}
            onDelete={() => deleteHabit.mutate(item.id)}
          />
        )}
        ListEmptyComponent={
          <Text style={styles.empty}>No habits yet. Tap &quot;+ New&quot; to create one.</Text>
        }
        contentContainerStyle={habits.length === 0 ? styles.emptyContainer : undefined}
      />
    </SafeAreaView>
  )
}

export default function HabitsScreen() {
  return (
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
      <HabitsContent />
    </ErrorBoundary>
  )
}

const styles = StyleSheet.create({
  ...listScreenStyles,
  actionIcon: { fontSize: 14 },
})
