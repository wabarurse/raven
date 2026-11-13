// shared/notesEngine/src/{attachmentTypes,embedSize,fileUrls,attachments}.ts — what kind a file
// is, how an embed's size is kept in its alt text, how a file is written into a note and how a
// place in a PDF is linked. Pure functions only; nothing here reads a file or the network.
import { attachmentKind, inferredMime } from '../../shared/notesEngine/src/attachmentTypes'
import { formatEmbedAlt, parseEmbedAlt, withEmbedSize } from '../../shared/notesEngine/src/embedSize'
import { stableFileUrl, stableThumbnailUrl } from '../../shared/notesEngine/src/fileUrls'
import { attachmentId, attachmentLink, attachmentMarkdown, attachmentPosition } from '../../shared/notesEngine/src/attachments'
import { MAX_VIDEO_BYTES } from '../../shared/notesEngine/src/fileUpload'

type Size = { width: number | null; height: number | null }
type Position = { page: number; selection?: [number, number]; text?: string }
type Cases = {
  types: { name: string; mime: string }[]
  alts: string[]
  formats: ({ label: string } & Size)[]
  resizes: ({ markdown: string } & Size)[]
  urls: string[]
  ids: { base: string; id: string }[]
  links: { src: string; label: string; position: Position | null }[]
  files: { name: string; url: string; mimeType: string }[]
}

export function attachments(cases: Cases): unknown {
  return {
    constants: { MAX_VIDEO_BYTES },
    types: cases.types.map(({ name, mime }) => ({ name, mime, inferred: inferredMime(name, mime), kind: attachmentKind(mime, name) })),
    alts: cases.alts.map(alt => ({ alt, ...parseEmbedAlt(alt) })),
    formats: cases.formats.map(({ label, width, height }) => ({ label, width, height, alt: formatEmbedAlt(label, { width, height }) })),
    resizes: cases.resizes.map(({ markdown, width, height }) => ({ markdown, width, height, resized: withEmbedSize(markdown, { width, height }) })),
    urls: cases.urls.map(url => ({ url, id: attachmentId(url), position: attachmentPosition(url) })),
    ids: cases.ids.map(({ base, id }) => ({ base, id, file: stableFileUrl(base, id), thumbnail: stableThumbnailUrl(base, id) })),
    links: cases.links.map(({ src, label, position }) => ({
      src, label, position,
      link: attachmentLink({ src, label, kind: 'pdf' }, position ?? undefined),
    })),
    files: cases.files.map(file => ({ ...file, markdown: attachmentMarkdown(file) })),
  }
}
