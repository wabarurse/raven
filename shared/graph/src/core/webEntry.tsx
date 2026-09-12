// Browser entry bundled (via build/bundle.mjs) into a single self-contained
// HTML string and loaded inside react-native-webview on mobile. It adapts the
// postMessage bridge to the same core <ForceGraph> the Electron wrapper uses.
import { useEffect, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { ForceGraph } from './ForceGraph'
import type {
  GraphInboundMessage,
  GraphLink,
  GraphNode,
  GraphOutboundMessage,
  GraphProps,
} from '../types'

interface RNWebView {
  postMessage: (msg: string) => void
}
declare global {
  interface Window {
    ReactNativeWebView?: RNWebView
  }
}

function emit(msg: GraphOutboundMessage): void {
  window.ReactNativeWebView?.postMessage(JSON.stringify(msg))
}

function App() {
  const [nodes, setNodes] = useState<GraphNode[]>([])
  const [links, setLinks] = useState<GraphLink[]>([])
  const [searchQuery, setSearchQuery] = useState<string | undefined>(undefined)
  // Explicit dimensions sent by the native wrapper; when absent the graph fills
  // the WebView viewport (which RN sizes via layout).
  const [dims, setDims] = useState<{ w?: number; h?: number }>({})
  const [display, setDisplay] = useState<GraphProps['display']>()
  const [resetToken, setResetToken] = useState(0)
  const [viewport, setViewport] = useState({ w: window.innerWidth, h: window.innerHeight })

  useEffect(() => {
    // Props arrive from the native side. RN's injectedJavaScript dispatches a
    // `message` event on both window and document depending on platform, so we
    // listen on both.
    const onMessage = (ev: MessageEvent | Event) => {
      const data = (ev as MessageEvent).data
      if (typeof data !== 'string') return
      let parsed: GraphInboundMessage
      try {
        parsed = JSON.parse(data)
      } catch {
        return
      }
      if (parsed?.type !== 'props') return
      setNodes(parsed.nodes ?? [])
      setLinks(parsed.links ?? [])
      setSearchQuery(parsed.searchQuery)
      setDims({ w: parsed.width, h: parsed.height })
      setDisplay(parsed.display)
      setResetToken(parsed.resetToken ?? 0)
    }
    window.addEventListener('message', onMessage)
    document.addEventListener('message', onMessage as EventListener)

    const onResize = () => setViewport({ w: window.innerWidth, h: window.innerHeight })
    window.addEventListener('resize', onResize)

    // Tell the native wrapper we are ready to receive the initial props.
    emit({ type: 'ready' })

    return () => {
      window.removeEventListener('message', onMessage)
      document.removeEventListener('message', onMessage as EventListener)
      window.removeEventListener('resize', onResize)
    }
  }, [])

  return (
    <ForceGraph
      nodes={nodes}
      links={links}
      searchQuery={searchQuery}
      width={dims.w ?? viewport.w}
      height={dims.h ?? viewport.h}
      onNodeClick={(id) => emit({ type: 'nodeClick', id })}
      display={display}
      resetToken={resetToken}
    />
  )
}

const container = document.getElementById('root')
if (container) {
  createRoot(container).render(<App />)
}
