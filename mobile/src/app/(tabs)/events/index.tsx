import { useRouter } from 'expo-router'
import { useCallback } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { FlatList, StyleSheet, Text, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { listScreenStyles } from '@/components/list-screen.styles'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useCreateEvent, useDeleteEvent, useEvents, useUpdateEvent } from '@/hooks/useEvents'
import type { Event } from '@/lib/api/types'
import { formatDate } from '@/lib/format'

function EventRow({
  event,
  onPress,
  onPin,
  onDelete,
}: {
  event: Event
  onPress: () => void
  onPin: () => void
  onDelete: () => void
}) {
  return (
    <TouchableOpacity style={styles.row} onPress={onPress} activeOpacity={0.7}>
      <View style={styles.rowContent}>
        <Text style={styles.rowTitle} numberOfLines={1}>
          {event.name || 'Untitled event'}
        </Text>
        <Text style={styles.rowDate}>{formatDate(event.startDate)}</Text>
      </View>
      <View style={styles.rowActions}>
        <TouchableOpacity onPress={onPin} hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}>
          <Text style={styles.actionIcon}>{event.isPinned ? '📌' : '🖈'}</Text>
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

function EventsContent() {
  const router = useRouter()
  const { data: events = [] } = useEvents()
  const createEvent = useCreateEvent()
  const updateEvent = useUpdateEvent()
  const deleteEvent = useDeleteEvent()

  const handleCreate = useCallback(() => {
    createEvent.mutate(
      { name: 'New event', start_date: new Date().toISOString() },
      { onSuccess: (event) => router.push(`/events/${event.id}`) },
    )
  }, [createEvent, router])

  return (
    <SafeAreaView style={styles.container} edges={['top']}>
      <View style={styles.header}>
        <Text style={styles.headerTitle}>Events</Text>
        <TouchableOpacity
          style={styles.newButton}
          onPress={handleCreate}
          disabled={createEvent.isPending}
        >
          <Text style={styles.newButtonText}>+ New</Text>
        </TouchableOpacity>
      </View>

      <FlatList
        data={events}
        keyExtractor={(e) => e.id}
        renderItem={({ item }) => (
          <EventRow
            event={item}
            onPress={() => router.push(`/events/${item.id}`)}
            onPin={() => updateEvent.mutate({ id: item.id, body: { is_pinned: !item.isPinned } })}
            onDelete={() => deleteEvent.mutate(item.id)}
          />
        )}
        ListEmptyComponent={
          <Text style={styles.empty}>No events yet. Tap &quot;+ New&quot; to create one.</Text>
        }
        contentContainerStyle={events.length === 0 ? styles.emptyContainer : undefined}
      />
    </SafeAreaView>
  )
}

export default function EventsScreen() {
  return (
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
      <EventsContent />
    </ErrorBoundary>
  )
}

const styles = StyleSheet.create({
  ...listScreenStyles,
  actionIcon: { fontSize: 14 },
})
