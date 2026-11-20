// shared/ui/src/lib/shareLinks.ts — the paths and wording shared with backend/internal/share, and
// what "open in browser" / "copy link" do for a public note, a private one and a bridge that
// fails. The bridge is a recorder: nothing is opened and nothing is copied.
import './runes'
import { initBridge, type Bridge } from '../../shared/ui/src/lib/platform'
import {
  LINK_COPIED, LINK_COPY_FAILED, LINK_OPEN_FAILED, NOTE_NOT_PUBLIC, SUBGRAPH_NOT_PUBLIC,
  copySubgraphLink, openGraphLink, openNoteLink, shareGraphPath, shareGraphUrl, shareNotePath, shareNoteUrl,
  shareSubgraphPath, shareSubgraphUrl,
} from '../../shared/ui/src/lib/shareLinks'
import { toasts } from '../../shared/ui/src/lib/toast.svelte'

type Cases = { ids: string[]; bases: string[]; notes: { id: string; isPublic: boolean }[] }

export async function shareLinks(cases: Cases): Promise<unknown> {
  let fail = false
  const opened: string[] = []
  const copied: string[] = []
  const bridge = {
    openExternal: async (url: string) => { if (fail) throw new Error('no opener'); opened.push(url) },
    copyText: async (text: string) => { if (fail) throw new Error('no clipboard'); copied.push(text) },
  } as unknown as Bridge
  ;(globalThis as { window?: unknown }).window = { __RAVEN_BRIDGE__: bridge }
  await initBridge(async () => bridge)

  // A toast schedules its own dismissal; the generator must not wait for it.
  const realTimeout = globalThis.setTimeout
  globalThis.setTimeout = (() => 0) as unknown as typeof setTimeout
  const act = async (bridgeFails: boolean, run: () => Promise<void>) => {
    fail = bridgeFails
    opened.length = 0
    copied.length = 0
    toasts.items = []
    await run()
    return { opened: [...opened], copied: [...copied], toasts: toasts.items.map(({ kind, message }) => ({ kind, message })) }
  }
  try {
    const base = cases.bases[0]
    return {
      messages: { LINK_OPEN_FAILED, NOTE_NOT_PUBLIC, SUBGRAPH_NOT_PUBLIC, LINK_COPIED, LINK_COPY_FAILED },
      graphPath: shareGraphPath,
      paths: cases.ids.map(id => ({ id, note: shareNotePath(id), subgraph: shareSubgraphPath(id) })),
      urls: cases.bases.map(base => ({
        base,
        graph: shareGraphUrl(base),
        ids: cases.ids.map(id => ({ id, note: shareNoteUrl(id, base), subgraph: shareSubgraphUrl(id, base) })),
      })),
      actions: await (async () => {
        const out: unknown[] = []
        for (const bridgeFails of [false, true]) {
          for (const note of cases.notes) {
            out.push({ action: 'openNote', note, base, bridgeFails, ...(await act(bridgeFails, () => openNoteLink(note, base))) })
            out.push({ action: 'copySubgraph', note, base, bridgeFails, ...(await act(bridgeFails, () => copySubgraphLink(note, base))) })
          }
          out.push({ action: 'openGraph', note: null, base, bridgeFails, ...(await act(bridgeFails, () => openGraphLink(base))) })
        }
        return out
      })(),
    }
  } finally {
    globalThis.setTimeout = realTimeout
  }
}
