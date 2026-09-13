// WAB-192 — Obsidian-style embed sizing.
//
// Obsidian stores an image's display size inside the alt text of the markdown
// embed: `![alt|640](src)` (width, aspect ratio kept) or `![alt|640x480](src)`.
// Keeping the size in the note text means a resize is an ordinary edit: it is
// autosaved, synced, survives reopening the note and renders the same on every
// platform. These helpers are platform-agnostic (used by the desktop CodeMirror
// widget, the mobile renderer and the PDF export).

export type EmbedSize = { width?: number | null; height?: number | null }

export type ParsedEmbedAlt = {
  /** Alt text with the size suffix removed. */
  label: string
  width: number | null
  height: number | null
}

const SIZE_SUFFIX = /^\s*(\d+)(?:x(\d+))?\s*$/
const EMBED_HEAD = /^!\[([^\]]*)\]\(/

/** Split `label|WxH` into its parts; anything that is not a size stays in the label. */
export function parseEmbedAlt(alt: string): ParsedEmbedAlt {
  const none = { label: alt, width: null, height: null }
  const pipe = alt.lastIndexOf('|')
  if (pipe === -1) return none
  const m = SIZE_SUFFIX.exec(alt.slice(pipe + 1))
  if (!m) return none
  const width = Number(m[1])
  const height = m[2] === undefined ? null : Number(m[2])
  if (!(width > 0) || (height !== null && !(height > 0))) return none
  return { label: alt.slice(0, pipe).trimEnd(), width, height }
}

/** Inverse of `parseEmbedAlt`. A height without a width is dropped (Obsidian has no `|xH`). */
export function formatEmbedAlt(label: string, size: EmbedSize): string {
  const width = size.width != null && size.width > 0 ? Math.round(size.width) : null
  if (width === null) return label
  const height = size.height != null && size.height > 0 ? Math.round(size.height) : null
  return height === null ? `${label}|${width}` : `${label}|${width}x${height}`
}

/**
 * Rewrite the size of a single `![alt](src …)` embed string. Text that is not
 * an embed is returned untouched; an empty size removes any existing suffix.
 */
export function withEmbedSize(markdown: string, size: EmbedSize): string {
  const wiki = /^!\[\[(file:[^\]|]+)(?:\|([^\]]*))?\]\]$/.exec(markdown)
  if (wiki) return `![[${wiki[1]}|${formatEmbedAlt(parseEmbedAlt(wiki[2] ?? '').label, size)}]]`
  const m = EMBED_HEAD.exec(markdown)
  if (!m) return markdown
  const { label } = parseEmbedAlt(m[1])
  return `![${formatEmbedAlt(label, size)}](${markdown.slice(m[0].length)}`
}

const escapeRegExp = (s: string): string => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')

/**
 * Rewrite the size of the first `![alt](src …)` embed in a whole note that has
 * exactly this raw alt and src (what a renderer without source offsets, such
 * as the mobile markdown AST, knows about an embed). Unchanged when not found.
 */
export function resizeEmbedInMarkdown(markdown: string, embed: { alt: string; src: string }, size: EmbedSize): string {
  const re = new RegExp(`!\\[${escapeRegExp(embed.alt)}\\]\\(${escapeRegExp(embed.src)}(?:\\s+"[^"]*")?\\)`)
  const m = re.exec(markdown)
  if (!m) return markdown
  return markdown.slice(0, m.index) + withEmbedSize(m[0], size) + markdown.slice(m.index + m[0].length)
}
