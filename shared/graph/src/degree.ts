export type EntityLink = {
  entityAType: string
  entityAId: string
  entityBType: string
  entityBId: string
}

export type EntityRef = { type: string; id: string }

export function entityKey(type: string, id: string): string {
  return `${type}:${id}`
}

/** Count the links incident to each entity in an undirected graph. */
export function entityDegrees(links: readonly EntityLink[]): Map<string, number> {
  const degrees = new Map<string, number>()

  for (const link of links) {
    const a = entityKey(link.entityAType, link.entityAId)
    const b = entityKey(link.entityBType, link.entityBId)
    degrees.set(a, (degrees.get(a) ?? 0) + 1)
    degrees.set(b, (degrees.get(b) ?? 0) + 1)
  }

  return degrees
}

export function degreeFor(degrees: ReadonlyMap<string, number>, type: string, id: string): number {
  return degrees.get(entityKey(type, id)) ?? 0
}

export function compareByDegree(
  degrees: ReadonlyMap<string, number>,
  a: EntityRef,
  b: EntityRef,
): number {
  return degreeFor(degrees, b.type, b.id) - degreeFor(degrees, a.type, a.id)
}

/** A gentle square-root scale keeps large graphs readable while preserving hierarchy. */
export function graphLabelFontSize(degree: number): number {
  return 10 + Math.sqrt(Math.max(0, degree)) * 3
}
