import { useRouter } from 'expo-router'
import { useCallback } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { FlatList, StyleSheet, Text, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { listScreenStyles } from '@/components/list-screen.styles'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useCreateTodo, useDeleteTodo, useTodos, useUpdateTodo } from '@/hooks/useTodos'
import type { Todo } from '@/lib/api/types'
import { formatDate } from '@/lib/format'

function TodoRow({
  todo,
  onPress,
  onToggleComplete,
  onPin,
  onDelete,
}: {
  todo: Todo
  onPress: () => void
  onToggleComplete: () => void
  onPin: () => void
  onDelete: () => void
}) {
  return (
    <TouchableOpacity style={styles.row} onPress={onPress} activeOpacity={0.7}>
      <TouchableOpacity onPress={onToggleComplete} hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}>
        <Text style={styles.actionIcon}>{todo.isCompleted ? '☑' : '☐'}</Text>
      </TouchableOpacity>
      <View style={[styles.rowContent, { marginLeft: 8 }]}>
        <Text style={styles.rowTitle} numberOfLines={1}>
          {todo.name || 'Untitled todo'}
        </Text>
        <Text style={styles.rowDate}>{todo.dueDate ? formatDate(todo.dueDate) : 'No due date'}</Text>
      </View>
      <View style={styles.rowActions}>
        <TouchableOpacity onPress={onPin} hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}>
          <Text style={styles.actionIcon}>{todo.isPinned ? '📌' : '🖈'}</Text>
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

function TodosContent() {
  const router = useRouter()
  const { data: todos = [] } = useTodos()
  const createTodo = useCreateTodo()
  const updateTodo = useUpdateTodo()
  const deleteTodo = useDeleteTodo()

  const handleCreate = useCallback(() => {
    createTodo.mutate(
      { name: 'New todo' },
      { onSuccess: (todo) => router.push(`/todos/${todo.id}`) },
    )
  }, [createTodo, router])

  return (
    <SafeAreaView style={styles.container} edges={['top']}>
      <View style={styles.header}>
        <Text style={styles.headerTitle}>Todos</Text>
        <TouchableOpacity
          style={styles.newButton}
          onPress={handleCreate}
          disabled={createTodo.isPending}
        >
          <Text style={styles.newButtonText}>+ New</Text>
        </TouchableOpacity>
      </View>

      <FlatList
        data={todos}
        keyExtractor={(t) => t.id}
        renderItem={({ item }) => (
          <TodoRow
            todo={item}
            onPress={() => router.push(`/todos/${item.id}`)}
            onToggleComplete={() =>
              updateTodo.mutate({ id: item.id, body: { is_completed: !item.isCompleted } })
            }
            onPin={() => updateTodo.mutate({ id: item.id, body: { is_pinned: !item.isPinned } })}
            onDelete={() => deleteTodo.mutate(item.id)}
          />
        )}
        ListEmptyComponent={
          <Text style={styles.empty}>No todos yet. Tap &quot;+ New&quot; to create one.</Text>
        }
        contentContainerStyle={todos.length === 0 ? styles.emptyContainer : undefined}
      />
    </SafeAreaView>
  )
}

export default function TodosScreen() {
  return (
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
      <TodosContent />
    </ErrorBoundary>
  )
}

const styles = StyleSheet.create({
  ...listScreenStyles,
  actionIcon: { fontSize: 14 },
})
