import type { EntityType, Link, Note } from '../lib/api/types'

/** Keep a migrated note's title anchored to its body, not its link preamble. */
export function noteLabel(content: string): string {
  return content.split('\n').find(line => line.trim() && !/^(\[\[[^\n]+\]\]\s*)+$/.test(line))?.slice(0, 60) || 'Empty note'
}

export function legacyWikiLinkUpdates(notes: Note[], links: Link[]) {
  const byId = new Map(notes.map(note => [note.id, note]))
  const targets = new Map<string, Map<string, string>>()
  function add(sourceType: EntityType, sourceId: string, type: EntityType, id: string) {
    const source = sourceType === 'note' ? byId.get(sourceId) : undefined
    if (!source || (type === 'note' && (id === sourceId || !byId.has(id)))) return
    const target = `${type}:${id}`
    // Match stable identity, independently of an optional (possibly renamed) alias.
    const present = [...source.content.matchAll(/\[\[([^\]|\n]+)(?:\|[^\]\n]*)?\]\]/g)]
      .some(match => match[1] === target)
    if (present) return
    const label = (type === 'note' ? noteLabel(byId.get(id)!.content) : `${type} (${id.slice(0, 8)})`)
      .replace(/[\[\]|\r\n]/g, ' ')
    if (!targets.has(sourceId)) targets.set(sourceId, new Map())
    targets.get(sourceId)!.set(target, `[[${target}|${label}]]`)
  }
  for (const link of links) {
    add(link.entityAType, link.entityAId, link.entityBType, link.entityBId)
    add(link.entityBType, link.entityBId, link.entityAType, link.entityAId)
  }
  return notes.flatMap(note => {
    const missing = targets.get(note.id)
    return missing?.size ? [{ id: note.id, content: `${[...missing.values()].join('\n')}\n\n${note.content}` }] : []
  })
}
