import { ScrollView, StyleSheet, TouchableOpacity, View } from 'react-native'
import { NoteIcon, type NoteIconName } from './NoteIcon'

const actions: { command: string; label: string; icon: NoteIconName }[] = [
  { command: 'undo', label: 'Undo', icon: 'undo' },
  { command: 'redo', label: 'Redo', icon: 'redo' },
  { command: 'wiki', label: 'Internal link', icon: 'link' },
  { command: 'task', label: 'Checklist', icon: 'checklist' },
  { command: 'attach', label: 'Attach file', icon: 'attach' },
  { command: 'heading', label: 'Heading', icon: 'heading' },
  { command: 'bold', label: 'Bold', icon: 'bold' },
  { command: 'italic', label: 'Italic', icon: 'italic' },
  { command: 'strike', label: 'Strikethrough', icon: 'strike' },
  { command: 'highlight', label: 'Highlight', icon: 'highlight' },
  { command: 'quote', label: 'Quote', icon: 'quote' },
  { command: 'code', label: 'Inline code', icon: 'code' },
  { command: 'fence', label: 'Code block', icon: 'code' },
  { command: 'bullet', label: 'Bullet list', icon: 'outline' },
  { command: 'ordered', label: 'Numbered list', icon: 'numbered' },
  { command: 'link', label: 'Web link', icon: 'link' },
  { command: 'callout', label: 'Callout', icon: 'callout' },
  { command: 'find', label: 'Find in note', icon: 'search' },
]

/** Native footer keeps tap targets outside WKWebView's keyboard/scroll viewport. */
export function MobileNoteToolbar({ theme, onCommand, onAttach, onDismiss }: {
  theme: 'light' | 'dark'; onCommand: (name: string) => void; onAttach: () => void; onDismiss: () => void
}) {
  const color = theme === 'light' ? '#555' : '#bbb'
  return <View accessibilityLabel="Formatting" style={[styles.bar, theme === 'light' && { backgroundColor: '#eee' }]}>
    <ScrollView horizontal showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="always" keyboardDismissMode="none" style={styles.actions} contentContainerStyle={styles.actionContent}>
      {actions.map(action => <TouchableOpacity key={action.command} accessibilityRole="button" accessibilityLabel={action.label} style={styles.button} onPress={() => action.command === 'attach' ? onAttach() : onCommand(action.command)}>
        <NoteIcon name={action.icon} color={color} size={20} />
      </TouchableOpacity>)}
    </ScrollView>
    <TouchableOpacity accessibilityRole="button" accessibilityLabel="Dismiss keyboard" style={[styles.button, styles.dismiss]} onPress={onDismiss}>
      <NoteIcon name="keyboard" color={color} size={21} />
    </TouchableOpacity>
  </View>
}

const styles = StyleSheet.create({
  bar: { flexDirection: 'row', alignItems: 'center', height: 44, flexShrink: 0, marginHorizontal: 6, marginTop: 4, marginBottom: 8, borderRadius: 24, overflow: 'hidden', backgroundColor: '#303030' },
  actions: { flex: 1 }, actionContent: { alignItems: 'center', paddingHorizontal: 2 },
  button: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' },
  dismiss: { borderLeftWidth: StyleSheet.hairlineWidth, borderLeftColor: '#555' },
})
