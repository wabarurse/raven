import type { AttachmentReply, AttachmentRequest } from '@notes-engine/editorBridge'
import { configureAttachments } from './runtime'

type Request = AttachmentRequest extends infer T ? T extends AttachmentRequest ? Omit<T, 'requestId'> : never : never
let sequence = 0
export const nextBridgeRequestId = () => 'web-' + (++sequence)
const pending = new Map<string, { resolve: (reply: AttachmentReply) => void; reject: (error: Error) => void; timer: ReturnType<typeof setTimeout> }>()
export function attachmentRequest(request: Request): Promise<AttachmentReply> {
  return new Promise((resolve, reject) => {
    const requestId = nextBridgeRequestId()
    const timer = setTimeout(() => { pending.delete(requestId); reject(new Error('The attachment request timed out. Please retry.')) }, 120000)
    pending.set(requestId, { resolve, reject, timer })
    window.ReactNativeWebView?.postMessage(JSON.stringify({ ...request, requestId }))
  })
}
export function receiveAttachment(reply: AttachmentReply) {
  const request = pending.get(reply.requestId)
  if (!request) return
  pending.delete(reply.requestId); clearTimeout(request.timer)
  if (reply.error) request.reject(new Error(reply.error)); else request.resolve(reply)
}
export function configureMobileAttachments() {
  configureAttachments({
    load: async target => {
      const result = await attachmentRequest({ type: 'attachment-load', target })
      if (result.base64 === undefined) throw new Error('The attachment did not finish loading. Please retry.')
      const binary = atob(result.base64), bytes = new Uint8Array(binary.length)
      for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i)
      return { bytes, name: result.name ?? target.label, mime: result.mime ?? (target.kind === 'pdf' ? 'application/pdf' : 'image/png') }
    },
    share: async target => { await attachmentRequest({ type: 'attachment-share', target }) },
    copy: async text => { await attachmentRequest({ type: 'attachment-copy', text }) },
  })
}
