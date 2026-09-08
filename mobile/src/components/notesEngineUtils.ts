export type EditorSelection = { start: number; end: number }

export type ChecklistEdit = {
  content: string
  selection: EditorSelection
}

type Insertion = { at: number; text: string }

const LIST_PREFIX_RE = /^(\s*)(?:[-*+]|\d+[.)])([ \t]+)/
const TASK_PREFIX_RE = /^(\s*)(?:[-*+]|\d+[.)])[ \t]+\[[ xX]\](?:[ \t]|$)/

function selectedLineStarts(content: string, selection: EditorSelection): number[] {
  const first = content.lastIndexOf('\n', Math.max(0, selection.start - 1)) + 1
  const endProbe =
    selection.end > selection.start && content[selection.end - 1] === '\n'
      ? selection.end - 1
      : selection.end

  const starts = [first]
  let cursor = first
  while (true) {
    const newline = content.indexOf('\n', cursor)
    if (newline < 0 || newline >= endProbe) break
    starts.push(newline + 1)
    cursor = newline + 1
  }
  return starts
}

function mapPosition(position: number, insertions: Insertion[], includeEqual: boolean): number {
  return (
    position +
    insertions.reduce(
      (delta, insertion) =>
        insertion.at < position || (includeEqual && insertion.at === position)
          ? delta + insertion.text.length
          : delta,
      0,
    )
  )
}

/** Add GFM task markers to every selected line without changing existing tasks. */
export function insertChecklist(
  content: string,
  selection: EditorSelection,
): ChecklistEdit {
  const insertions: Insertion[] = []

  for (const lineStart of selectedLineStarts(content, selection)) {
    const newline = content.indexOf('\n', lineStart)
    const lineEnd = newline < 0 ? content.length : newline
    const line = content.slice(lineStart, lineEnd)
    if (TASK_PREFIX_RE.test(line)) continue

    const listPrefix = LIST_PREFIX_RE.exec(line)
    if (listPrefix) {
      insertions.push({
        at: lineStart + listPrefix[0].length,
        text: '[ ] ',
      })
      continue
    }

    const indentLength = /^\s*/.exec(line)?.[0].length ?? 0
    insertions.push({ at: lineStart + indentLength, text: '- [ ] ' })
  }

  let nextContent = content
  for (const insertion of [...insertions].sort((a, b) => b.at - a.at)) {
    nextContent =
      nextContent.slice(0, insertion.at) + insertion.text + nextContent.slice(insertion.at)
  }

  const collapsed = selection.start === selection.end
  return {
    content: nextContent,
    selection: {
      start: mapPosition(selection.start, insertions, collapsed),
      end: mapPosition(selection.end, insertions, true),
    },
  }
}

const TASK_LINE_RE = /^(\s*(?:[-*+]|\d+[.)])\s+)\[([ xX])\](?=\s|$)/gm
const TASK_LINK_PREFIX = 'twozero-task:'

/**
 * Turn task markers into private Markdown links. The mobile renderer uses the
 * encoded source offset to make the glyph tappable without changing note data.
 */
export function renderInteractiveChecklists(content: string): string {
  return content.replace(TASK_LINE_RE, (match, prefix: string, mark: string, offset: number) => {
    const markerOffset = offset + prefix.length
    const checked = mark !== ' '
    const glyph = checked ? '☑' : '☐'
    return `${prefix}[${glyph}](${TASK_LINK_PREFIX}${markerOffset}:${checked ? '1' : '0'})`
  })
}

export function parseTaskLink(href: string): { offset: number; checked: boolean } | null {
  if (!href.startsWith(TASK_LINK_PREFIX)) return null
  const match = /^(\d+):([01])$/.exec(href.slice(TASK_LINK_PREFIX.length))
  if (!match) return null
  return { offset: Number(match[1]), checked: match[2] === '1' }
}

/** Toggle only a validated task marker at the source offset embedded above. */
export function toggleTaskAtOffset(content: string, offset: number): string {
  const marker = content.slice(offset, offset + 3)
  if (!/^\[[ xX]\]$/.test(marker)) return content
  const nextMark = marker[1] === ' ' ? 'x' : ' '
  return content.slice(0, offset + 1) + nextMark + content.slice(offset + 2)
}
