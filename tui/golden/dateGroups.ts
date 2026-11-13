// shared/notesEngine/src/dateGroups.ts — every case runs once per zone, with `process.env.TZ`
// switched before any Date is made (Node re-reads it on assignment). A date written as
// [year, month, day, hour] is that wall-clock time in the zone under test, the way the vitest
// file's `local()` builds its timestamps; a string is passed through as written.
import { dateBucket, groupByDate, plural } from '../../shared/notesEngine/src/dateGroups'

type Wall = [number, number, number, number]
type When = Wall | string
type Cases = {
  zones: string[]
  bucket: { now: Wall; dates: When[] }[]
  group: { name: string; now: Wall; rows: { id: string; at: When }[] }[]
  plural: [number, string][]
}

const wall = ([y, m, d, h]: Wall): Date => new Date(y, m - 1, d, h)
const iso = (when: When): string => (typeof when === 'string' ? when : wall(when).toISOString())
// -Infinity (the undated group) is not JSON: it is written as null.
const finite = (n: number): number | null => (Number.isFinite(n) ? n : null)

export function dateGroups(cases: Cases): unknown {
  const original = process.env.TZ
  const bucket: unknown[] = []
  const group: unknown[] = []
  for (const tz of cases.zones) {
    process.env.TZ = tz
    for (const { now, dates } of cases.bucket) {
      for (const date of dates) {
        const result = dateBucket(iso(date), wall(now))
        bucket.push({ tz, now: wall(now).getTime(), iso: iso(date), result: { ...result, start: finite(result.start) } })
      }
    }
    for (const { name, now, rows } of cases.group) {
      const stamped = rows.map(row => ({ id: row.id, at: iso(row.at) }))
      const result = groupByDate(stamped, row => row.at, wall(now)).map(g => ({ key: g.key, label: g.label, items: g.items.map(row => row.id) }))
      group.push({ name: `${name} (${tz})`, tz, now: wall(now).getTime(), rows: stamped, result })
    }
  }
  if (original === undefined) delete process.env.TZ
  else process.env.TZ = original
  return { bucket, group, plural: cases.plural.map(([count, noun]) => ({ count, noun, result: plural(count, noun) })) }
}
