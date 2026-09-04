import { createServer, type Server } from 'http'

// The renderer bakes VITE_API_URL at build time (default http://localhost:8080).
// When nothing listens there, host a minimal stub so a spec never depends on a
// backend being up: empty lists for every GET, the sync wire envelopes for
// pull/push, `{data:{}}` otherwise. Resolves null when the port is taken (a
// real backend is running — the app talks to that instead). Same behaviour as
// the inline copy in task-checkbox.spec.ts (WAB-122).
export function startStubApi(port = 8080): Promise<Server | null> {
  return new Promise((resolve) => {
    const server = createServer((req, res) => {
      const url = req.url ?? '/'
      const now = new Date().toISOString()
      let data: unknown
      if (url.startsWith('/api/sync/pull')) data = { serverTime: now, notes: [], files: [] }
      else if (url.startsWith('/api/sync/push')) data = { serverTime: now, applied: { notes: 0, files: 0 } }
      else if (req.method === 'GET') data = []
      else data = {}
      req.resume()
      req.on('end', () => {
        res.writeHead(200, { 'content-type': 'application/json' })
        res.end(JSON.stringify({ data }))
      })
    })
    server.once('error', () => resolve(null)) // EADDRINUSE → a real backend is running
    server.listen(port, '127.0.0.1', () => resolve(server))
  })
}

export function stopStubApi(server: Server | null): Promise<void> {
  return new Promise((done) => (server ? server.close(() => done()) : done()))
}
