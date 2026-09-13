import { Directory, File, Paths } from 'expo-file-system'
import * as Clipboard from 'expo-clipboard'
import * as Sharing from 'expo-sharing'
import * as Print from 'expo-print'
import { attachmentLocalFile } from '@notes-engine'
import type { AttachmentReply, EditorOutbound } from '@notes-engine/editorBridge'

/** Both the note editor and the file screen use this native cache/share bridge. */
export async function handleAttachmentMessage(message: EditorOutbound, reply: (value: AttachmentReply) => void): Promise<boolean> {
  if (!['attachment-load', 'attachment-share', 'attachment-copy', 'note-export'].includes(message.type) || !('requestId' in message)) return false
  try {
    if (message.type === 'attachment-load') {
      const { uri, file } = await attachmentLocalFile(message.target)
      reply({ type: 'attachment-result', requestId: message.requestId, base64: await new File(uri).base64(), mime: file?.mimeType, name: file?.name })
      return true
    }
    if (message.type === 'attachment-share') {
      const { uri, file } = await attachmentLocalFile(message.target)
      if (!await Sharing.isAvailableAsync()) throw new Error('Sharing is unavailable on this device.')
      const folder = new Directory(Paths.cache, 'twozero-shares', String(Date.now())); folder.create({ intermediates: true, idempotent: true })
      const name = (file?.name ?? message.target.label).replace(/[\x00-\x1f/\\]/g, '_') || 'Attachment'
      const ext = uri.split('.').at(-1) ?? ''
      const copy = new File(folder, name.includes('.') || !ext ? name : name + '.' + ext)
      try { new File(uri).copy(copy); await Sharing.shareAsync(copy.uri, { mimeType: file?.mimeType, dialogTitle: file?.name ?? message.target.label }) }
      finally { if (folder.exists) folder.delete() }
    } else if (message.type === 'attachment-copy') await Clipboard.setStringAsync(message.text)
    else if (message.type === 'note-export') {
      if (!await Sharing.isAvailableAsync()) throw new Error('Sharing is unavailable on this device.')
      const result = await Print.printToFileAsync({ html: message.html })
      try { await Sharing.shareAsync(result.uri, { mimeType: 'application/pdf', UTI: 'com.adobe.pdf' }) }
      finally { const file = new File(result.uri); if (file.exists) file.delete() }
    }
    reply({ type: 'attachment-result', requestId: message.requestId })
  } catch (error) { reply({ type: 'attachment-result', requestId: message.requestId, error: error instanceof Error ? error.message : 'Could not open the attachment. Please retry.' }) }
  return true
}
