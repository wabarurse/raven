// The handwritten-notes blob store on the device: files under Documents/
// through TwozeroNative (see src/hnotes/store.ts for the layout).
import { authHeadersFor } from '@notes-engine/apiFetch'
import { apiBaseUrl } from '@ui/lib/config'
import type { HnoteBlobs } from '@mobile/hnotes/store'
import { fileUrl } from './files'
import { twozeroNative } from './native'

export function nativeHnoteBlobs(): HnoteBlobs {
  const native = twozeroNative()
  return {
    url: fileUrl,
    importFile: (from, rel, copy) => native.blobImport({ from, rel, copy }),
    remove: (rel) => native.blobRemove({ rel }),
    rename: (from, to) => native.blobRename({ from, to }),
    copy: async (from, to) => (await native.blobCopy({ from, to })).copied,
    // The api token goes only to our own API (handwritten blobs live behind it), never to a presigned URL.
    download: (url, rel) => native.blobDownload({ url, rel, headers: authHeadersFor(url, apiBaseUrl()) }),
    upload: (url, rel) => native.blobUpload({ url, rel, contentType: 'application/octet-stream', headers: authHeadersFor(url, apiBaseUrl()) }),
  }
}
