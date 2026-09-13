import { useRef, useState } from 'react'
import { Stack, useLocalSearchParams, useRouter } from 'expo-router'
import { ActivityIndicator, StyleSheet, Text, TextInput, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { WebView } from 'react-native-webview'
import { attachmentTarget, useFiles, useRenameFile } from '@notes-engine'
import type { EditorInbound, EditorOutbound } from '@notes-engine/editorBridge'
import { handleAttachmentMessage } from '@/lib/attachmentBridge'
import { NOTES_HTML } from '@/generated/notesHtml'

export default function AttachmentScreen() {
  const { id } = useLocalSearchParams<{ id: string }>(), router = useRouter()
  const { data: files = [], isLoading } = useFiles(), rename = useRenameFile()
  const file = files.find(file => file.id === id)
  const web = useRef<WebView>(null)
  const [editing, setEditing] = useState(false), [name, setName] = useState(''), [error, setError] = useState(''), [attempt, setAttempt] = useState(0)
  const back = () => { if (router.canGoBack()) router.back(); else router.replace('/(tabs)/notes') }
  const send = (message: EditorInbound) => web.current?.injectJavaScript(`window.dispatchEvent(new MessageEvent('message',{data:${JSON.stringify(JSON.stringify(message))}}));true;`)
  return <SafeAreaView style={styles.screen}>
    <Stack.Screen options={{ headerShown: false }} />
    <View style={styles.header}><TouchableOpacity accessibilityLabel="Back to notes" onPress={back} style={styles.button}><Text style={styles.text}>‹ Notes</Text></TouchableOpacity><Text numberOfLines={1} style={[styles.text, { flex: 1 }]}>{file?.name ?? 'Attachment'}</Text><TouchableOpacity accessibilityLabel="Rename attachment" style={styles.button} onPress={() => { setName(file?.name ?? ''); setEditing(true) }}><Text style={styles.text}>Rename</Text></TouchableOpacity></View>
    {editing && <View style={styles.header}><TextInput accessibilityLabel="Attachment name" value={name} onChangeText={setName} style={[styles.text, { flex: 1, padding: 12 }]} /><TouchableOpacity style={styles.button} onPress={() => setEditing(false)}><Text style={styles.text}>Cancel</Text></TouchableOpacity><TouchableOpacity style={styles.button} onPress={async () => { try { await rename.mutateAsync({ id, name }); setEditing(false); setAttempt(value => value + 1) } catch (e) { setError(e instanceof Error ? e.message : 'Could not rename attachment.') } }}><Text style={styles.text}>Save</Text></TouchableOpacity></View>}
    {!!error && <TouchableOpacity onPress={() => { setError(''); setAttempt(value => value + 1) }}><Text style={{ color: '#fca5a5', padding: 12 }}>{error} Tap to retry.</Text></TouchableOpacity>}
    {isLoading ? <ActivityIndicator color="#a78bfa" /> : !file ? <Text style={styles.text}>This attachment is unavailable. Sync and retry.</Text> : <WebView key={attempt} ref={web} source={{ html: NOTES_HTML }} originWhitelist={['*']} javaScriptEnabled domStorageEnabled style={styles.screen}
      onMessage={async event => {
        let message: EditorOutbound
        try { message = JSON.parse(event.nativeEvent.data) } catch { return }
        if (await handleAttachmentMessage(message, send)) return
        if (message.type === 'ready') send({ type: 'view-attachment', target: attachmentTarget(file) })
        else if (message.type === 'close-attachment') back()
        else if (message.type === 'error') setError('The attachment viewer could not load.')
      }} onError={() => setError('The attachment viewer could not load.')} onContentProcessDidTerminate={() => setError('The attachment viewer was interrupted.')}
      onShouldStartLoadWithRequest={request => request.url === 'about:blank' || /^(data|blob):/.test(request.url)} />}
  </SafeAreaView>
}
const styles = StyleSheet.create({ screen: { flex: 1, backgroundColor: '#1e1e1e' }, header: { flexDirection: 'row', alignItems: 'center', borderBottomWidth: 1, borderBottomColor: '#333' }, text: { color: '#dadada', fontSize: 15 }, button: { padding: 12, minHeight: 44, justifyContent: 'center' } })
