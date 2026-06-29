import { useLocalSearchParams, useRouter } from 'expo-router'
import { ErrorBoundary } from 'react-error-boundary'
import { ActivityIndicator, ScrollView, StyleSheet, Switch, Text, TextInput, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { LinkPicker } from '@/components/LinkPicker'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useDeleteEvent, useEvent, useUpdateEvent } from '@/hooks/useEvents'
import { useState } from 'react'

function EventDetailContent() {
  const { id } = useLocalSearchParams<{ id: string }>()
  const router = useRouter()
  const { data: event, isLoading } = useEvent(id)
  const updateEvent = useUpdateEvent()
  const deleteEvent = useDeleteEvent()
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)

  function handleDelete() {
    if (!id) return
    deleteEvent.mutate(id, { onSuccess: () => router.back() })
  }

  if (isLoading) {
    return (
      <View style={styles.center}>
        <ActivityIndicator color="#737373" />
      </View>
    )
  }

  if (!event) return null

  return (
    <SafeAreaView style={styles.container} edges={['bottom']}>
      <View style={styles.toolbar}>
        <TouchableOpacity onPress={() => setLinkPickerOpen(true)} style={styles.linkButton}>
          <Text style={styles.linkButtonText}>Link...</Text>
        </TouchableOpacity>
        <TouchableOpacity
          onPress={handleDelete}
          disabled={deleteEvent.isPending}
          style={styles.deleteButton}
        >
          <Text style={styles.deleteButtonText}>Delete</Text>
        </TouchableOpacity>
      </View>

      {linkPickerOpen && id && (
        <LinkPicker entityType="event" entityId={id} onClose={() => setLinkPickerOpen(false)} />
      )}

      <ScrollView contentContainerStyle={styles.content}>
        <TextInput
          style={styles.nameInput}
          value={event.name}
          onChangeText={(value) => updateEvent.mutate({ id, body: { name: value } })}
          placeholder="Event name"
          placeholderTextColor="#525252"
        />

        <View style={styles.field}>
          <Text style={styles.fieldLabel}>Start (ISO 8601)</Text>
          <TextInput
            style={styles.fieldInput}
            value={event.startDate}
            onChangeText={(value) => updateEvent.mutate({ id, body: { start_date: value } })}
            placeholder="2026-06-20T09:00:00Z"
            placeholderTextColor="#525252"
            autoCorrect={false}
            spellCheck={false}
          />
        </View>

        <View style={styles.field}>
          <Text style={styles.fieldLabel}>End (ISO 8601)</Text>
          <TextInput
            style={styles.fieldInput}
            value={event.endDate ?? ''}
            onChangeText={(value) =>
              updateEvent.mutate({ id, body: { end_date: value || null } })
            }
            placeholder="No end date"
            placeholderTextColor="#525252"
            autoCorrect={false}
            spellCheck={false}
          />
        </View>

        <View style={styles.switchRow}>
          <Text style={styles.fieldLabel}>All day</Text>
          <Switch
            value={event.isAllDay}
            onValueChange={(value) => updateEvent.mutate({ id, body: { is_all_day: value } })}
          />
        </View>
      </ScrollView>
    </SafeAreaView>
  )
}

export default function EventDetailScreen() {
  return (
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
      <EventDetailContent />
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
