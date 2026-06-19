import { StyleSheet } from 'react-native'

// Shared chrome for the Notes and Hnotes list screens — header bar, row layout,
// and empty state are identical between the two; only a few row-specific
// styles (e.g. Notes' pin icon) live in each screen.
export const listScreenStyles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0a0a0a' },
  header: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    paddingHorizontal: 16,
    paddingVertical: 12,
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
  },
  headerTitle: { fontSize: 17, fontWeight: '600', color: '#e5e5e5' },
  newButton: {
    backgroundColor: '#262626',
    paddingHorizontal: 12,
    paddingVertical: 6,
    borderRadius: 8,
  },
  newButtonText: { fontSize: 13, color: '#d4d4d4' },
  center: { flex: 1, alignItems: 'center', justifyContent: 'center', gap: 6 },
  row: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 16,
    paddingVertical: 12,
    borderBottomWidth: 1,
    borderBottomColor: '#1a1a1a',
  },
  rowContent: { flex: 1, marginRight: 8 },
  rowTitle: { fontSize: 14, color: '#d4d4d4' },
  rowDate: { fontSize: 11, color: '#525252', marginTop: 2 },
  rowActions: { flexDirection: 'row', alignItems: 'center' },
  deleteIcon: { fontSize: 18, color: '#525252', fontWeight: '300' },
  empty: { fontSize: 13, color: '#525252', textAlign: 'center', paddingTop: 24 },
  emptyContainer: { flex: 1, justifyContent: 'center' },
})
