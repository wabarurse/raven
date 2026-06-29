import { useLocalSearchParams, useRouter } from 'expo-router'
import { ErrorBoundary } from 'react-error-boundary'
import { ActivityIndicator, ScrollView, StyleSheet, Switch, Text, TextInput, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { LinkPicker } from '@/components/LinkPicker'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useDeleteTodo, useTodo, useUpdateTodo } from '@/hooks/useTodos'
import { useState } from 'react'

function TodoDetailContent() {
  const { id } = useLocalSearchParams<{ id: string }>()
  const router = useRouter()
  const { data: todo, isLoading } = useTodo(id)
  const updateTodo = useUpdateTodo()
  const deleteTodo = useDeleteTodo()
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)

  function handleDelete() {
    if (!id) return
    deleteTodo.mutate(id, { onSuccess: () => router.back() })
  }

  if (isLoading) {
    return (
      <View style={styles.center}>
        <ActivityIndicator color="#737373" />
      </View>
    )
  }

  if (!todo) return null

  return (
    <SafeAreaView style={styles.container} edges={['bottom']}>
      <View style={styles.toolbar}>
        <TouchableOpacity onPress={() => setLinkPickerOpen(true)} style={styles.linkButton}>
          <Text style={styles.linkButtonText}>Link...</Text>
        </TouchableOpacity>
        <TouchableOpacity
          onPress={handleDelete}
          disabled={deleteTodo.isPending}
          style={styles.deleteButton}
        >
          <Text style={styles.deleteButtonText}>Delete</Text>
        </TouchableOpacity>
      </View>

      {linkPickerOpen && id && (
        <LinkPicker entityType="todo" entityId={id} onClose={() => setLinkPickerOpen(false)} />
      )}

      <ScrollView contentContainerStyle={styles.content}>
        <TextInput
          style={styles.nameInput}
          value={todo.name}
          onChangeText={(value) => updateTodo.mutate({ id, body: { name: value } })}
          placeholder="Todo name"
          placeholderTextColor="#525252"
        />

        <View style={styles.field}>
          <Text style={styles.fieldLabel}>Due date (YYYY-MM-DD)</Text>
          <TextInput
            style={styles.fieldInput}
            value={todo.dueDate ?? ''}
            onChangeText={(value) =>
              updateTodo.mutate({ id, body: { due_date: value || null } })
            }
            placeholder="No due date"
            placeholderTextColor="#525252"
            autoCorrect={false}
            spellCheck={false}
          />
        </View>

        <View style={styles.switchRow}>
          <Text style={styles.fieldLabel}>Completed</Text>
          <Switch
            value={todo.isCompleted}
            onValueChange={(value) => updateTodo.mutate({ id, body: { is_completed: value } })}
          />
        </View>
      </ScrollView>
    </SafeAreaView>
  )
}

export default function TodoDetailScreen() {
  return (
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
      <TodoDetailContent />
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
  field: { gap: 6 },
  fieldLabel: { fontSize: 12, color: '#737373', textTransform: 'uppercase', letterSpacing: 0.5 },
  fieldInput: {
    borderWidth: 1,
    borderColor: '#262626',
    borderRadius: 8,
    paddingHorizontal: 12,
    paddingVertical: 8,
    fontSize: 14,
    color: '#e5e5e5',
  },
  switchRow: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between' },
})
