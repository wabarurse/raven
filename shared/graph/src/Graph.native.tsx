// React Native wrapper: loads the bundled web core inside react-native-webview
// and bridges props in / onNodeClick out over postMessage. This file imports
// ONLY react-native-webview + the generated HTML string — never the heavy
// react-force-graph-2d package.
import { useCallback, useEffect, useRef } from 'react'
import { WebView, type WebViewMessageEvent } from 'react-native-webview'
import { GRAPH_HTML } from './generated/graphHtml'
import type { GraphInboundMessage, GraphOutboundMessage, GraphProps } from './types'

export function Graph({ nodes, links, searchQuery, onNodeClick, width, height }: GraphProps) {
  const webRef = useRef<WebView>(null)
  const readyRef = useRef(false)

  const pushProps = useCallback(() => {
    if (!readyRef.current || !webRef.current) return
    const payload: GraphInboundMessage = { type: 'props', nodes, links, searchQuery, width, height }
    // Dispatch a `message` event inside the WebView with the serialized props.
    const json = JSON.stringify(JSON.stringify(payload))
    webRef.current.injectJavaScript(
      `window.dispatchEvent(new MessageEvent('message',{data:${json}}));true;`,
    )
  }, [nodes, links, searchQuery, width, height])

  // Re-push whenever the inputs change (no-op until the web core reports ready).
  useEffect(() => {
    pushProps()
  }, [pushProps])

  const handleMessage = useCallback(
    (event: WebViewMessageEvent) => {
      let msg: GraphOutboundMessage
      try {
        msg = JSON.parse(event.nativeEvent.data)
      } catch {
        return
      }
      if (msg.type === 'ready') {
        readyRef.current = true
        pushProps()
      } else if (msg.type === 'nodeClick') {
        onNodeClick?.(msg.id)
      }
    },
    [onNodeClick, pushProps],
  )

  return (
    <WebView
      ref={webRef}
      originWhitelist={['*']}
      source={{ html: GRAPH_HTML }}
      onMessage={handleMessage}
      javaScriptEnabled
      domStorageEnabled
      style={{ flex: 1, backgroundColor: 'transparent' }}
    />
  )
}
