// WAB-252: the explorer's date groups. When the list is sorted by a time, its
// rows fold under "today", "yesterday", "this week", "last week", "this month",
// then one group per month of the past year ("august", "october 2025") and one
// per year further back. Framework-free, so v1's React explorer and the shared
// Svelte explorer render the same groups. Labels are lowercase interface text.

export type DateGroup<T> = { key: string; label: string; items: T[] }

const MONTHS = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december']

type Bucket = { key: string; label: string; start: number }

const day = (date: Date, shift = 0) => new Date(date.getFullYear(), date.getMonth(), date.getDate() + shift)
/** Weeks start on Monday. */
const week = (date: Date, shift = 0) => day(date, -((date.getDay() + 6) % 7) + shift * 7)
const month = (date: Date, shift = 0) => new Date(date.getFullYear(), date.getMonth() + shift, 1)

/** The group an ISO timestamp belongs to, relative to `now` (local time). A future date counts as today. */
export function dateBucket(iso: string, now: Date = new Date()): Bucket {
  const when = new Date(iso)
  if (Number.isNaN(when.getTime())) return { key: 'undated', label: 'undated', start: Number.NEGATIVE_INFINITY }
  const at = when.getTime()
  const named: [string, Date][] = [
    ['today', day(now)],
    ['yesterday', day(now, -1)],
    ['this week', week(now)],
    ['last week', week(now, -1)],
    ['this month', month(now)],
  ]
  for (const [label, start] of named) if (at >= start.getTime()) return { key: label, label, start: start.getTime() }
  const first = month(when)
  if (at >= month(now, -11).getTime()) {
    const label = MONTHS[when.getMonth()] + (when.getFullYear() === now.getFullYear() ? '' : ' ' + when.getFullYear())
    return { key: `month:${when.getFullYear()}-${when.getMonth() + 1}`, label, start: first.getTime() }
  }
  const year = new Date(when.getFullYear(), 0, 1)
  return { key: `year:${when.getFullYear()}`, label: String(when.getFullYear()), start: year.getTime() }
}

/**
 * Fold `items` into date groups, newest group first. Items keep their given
 * order inside a group (so a bookmarked note still leads its group).
 */
export function groupByDate<T>(items: readonly T[], date: (item: T) => string, now: Date = new Date()): DateGroup<T>[] {
  const groups = new Map<string, DateGroup<T> & { start: number }>()
  for (const item of items) {
    const bucket = dateBucket(date(item), now)
    let group = groups.get(bucket.key)
    if (!group) groups.set(bucket.key, (group = { ...bucket, items: [] }))
    group.items.push(item)
  }
  return [...groups.values()].sort((a, b) => b.start - a.start).map(({ key, label, items }) => ({ key, label, items }))
}

/** "1 note", "3 notes": a count with its noun, never "1 notes". */
export function plural(count: number, noun: string): string {
  return `${count} ${noun}${count === 1 ? '' : 's'}`
}
