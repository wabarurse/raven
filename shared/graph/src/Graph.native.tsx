import { useCallback, useEffect, useRef, useState } from 'react'
import { ActivityIndicator, StyleSheet, Text, TouchableOpacity, View } from 'react-native'
import { WebView, type WebViewMessageEvent } from 'react-native-webview'
import { GRAPH_HTML } from './generated/graphHtml'
import type { GraphInboundMessage, GraphOutboundMessage, GraphProps } from './types'

export function Graph(props: GraphProps) {
  const webRef = useRef<WebView>(null)
  const ready = useRef(false)
  const latest = useRef(props)
  latest.current = props
  const [attempt, setAttempt] = useState(0)
  const [status, setStatus] = useState<'loading' | 'ready' | 'error'>('loading')
  const [size, setSize] = useState({ width: 0, height: 0 })
  const pushProps = useCallback(() => {
    if (!ready.current) return
    const payload: GraphInboundMessage = { type: 'props', ...latest.current, width: latest.current.width ?? size.width, height: latest.current.height ?? size.height }
    webRef.current?.injectJavaScript(`window.dispatchEvent(new MessageEvent('message',{data:${JSON.stringify(JSON.stringify(payload))}}));true;`)
  }, [size])
  useEffect(() => { pushProps() }, [props.nodes, props.links, props.searchQuery, props.display, props.resetToken, props.width, props.height, pushProps])
  useEffect(() => {
    const timer = setTimeout(() => { if (!ready.current) setStatus('error') }, 10000)
    return () => clearTimeout(timer)
  }, [attempt])
  const handleMessage = useCallback((event: WebViewMessageEvent) => {
    let message: GraphOutboundMessage
    try { message = JSON.parse(event.nativeEvent.data) } catch { return }
    if (message.type === 'ready') { ready.current = true; setStatus('ready'); pushProps() }
    else if (message.type === 'nodeClick') latest.current.onNodeClick?.(message.id)
    else if (message.type === 'error') { ready.current = false; setStatus('error') }
  }, [pushProps])
  return <View style={styles.container} onLayout={e => setSize({ width: e.nativeEvent.layout.width, height: e.nativeEvent.layout.height })}>
    <WebView key={attempt} ref={webRef} source={{ html: GRAPH_HTML }} originWhitelist={['*']}
      onMessage={handleMessage} javaScriptEnabled domStorageEnabled
      onLoadStart={() => { ready.current = false; setStatus('loading') }}
      onError={() => { ready.current = false; setStatus('error') }}
      onContentProcessDidTerminate={() => { ready.current = false; setStatus('error') }}
      onShouldStartLoadWithRequest={request => request.url === 'about:blank' || request.url.startsWith('data:')}
      style={styles.container} />
    {status !== 'ready' && <View style={styles.overlay}>
      {status === 'loading' ? <><ActivityIndicator color="#a78bfa" /><Text style={styles.text}>Loading graph…</Text></>
        : <><Text style={styles.text}>The graph could not load.</Text><TouchableOpacity accessibilityRole="button" onPress={() => { ready.current = false; setStatus('loading'); setAttempt(value => value + 1) }} style={styles.button}><Text style={styles.text}>Retry graph</Text></TouchableOpacity></>}
    </View>}
  </View>
}
const styles = StyleSheet.create({ container: { flex: 1, backgroundColor: '#1e1e1e' }, overlay: { position: 'absolute', top: 0, bottom: 0, left: 0, right: 0, alignItems: 'center', justifyContent: 'center', gap: 12, backgroundColor: '#1e1e1e' }, text: { color: '#d4d4d4' }, button: { padding: 14, backgroundColor: '#262626', borderRadius: 8 } })
