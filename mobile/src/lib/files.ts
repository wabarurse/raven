// Where on-device data lives. The paths are the Expo app's, on purpose: the
// Capacitor app ships under the same bundle id, so an update keeps every
// unsynced note — expo-sqlite kept databases in Documents/SQLite/ and
// expo-file-system's Paths.document is Documents/, which is where the blob
// stores (files/…, hnotes/…) already are.
import { Capacitor } from '@capacitor/core'

const dev = import.meta.env.VITE_IS_DEV === 'true'
/** Notes + attachments mirror (shared/notesEngine). */
export const NOTES_DB = dev ? 'twozero-dev.db' : 'twozero.db'
/** Handwritten notes (src/hnotes), a separate file as before. */
export const HNOTES_DB = dev ? 'hnotes-dev.db' : 'hnotes.db'

let documents = ''
let cache = ''

export function setDirectories(dirs: { documents: string; cache: string }): void {
  documents = dirs.documents.endsWith('/') ? dirs.documents : dirs.documents + '/'
  cache = dirs.cache.endsWith('/') ? dirs.cache : dirs.cache + '/'
}

const encode = (rel: string) => rel.split('/').map(encodeURIComponent).join('/')

/** file:// URL of a stored blob — what native code (PencilKit, PDFKit) reads. */
export function fileUrl(rel: string): string {
  return documents + encode(rel)
}

/** file:// URL for a scratch file in the cache directory. */
export function cacheUrl(name: string): string {
  return cache + encode(name)
}

/** A URL the webview can load for a file:// URL (Capacitor's file route; a no-op off-device). */
export function webUrl(url: string): string {
  return Capacitor.convertFileSrc(url)
}
