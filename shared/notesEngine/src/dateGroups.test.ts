import { describe, expect, it } from 'vitest'
import { dateBucket, groupByDate, plural } from './dateGroups'

// A Wednesday at noon: the week started on Monday the 21st.
const now = new Date(2026, 8, 23, 12, 0, 0)
const local = (y: number, m: number, d: number, h = 9) => new Date(y, m - 1, d, h).toISOString()
const label = (iso: string) => dateBucket(iso, now).label

describe('dateBucket', () => {
  it('names the recent days and weeks', () => {
    expect(label(local(2026, 9, 23, 8))).toBe('today')
    expect(label(local(2026, 9, 23, 23))).toBe('today') // later today
    expect(label(local(2026, 9, 24))).toBe('today') // a clock ahead of ours still reads as today
    expect(label(local(2026, 9, 22))).toBe('yesterday')
    expect(label(local(2026, 9, 21))).toBe('this week') // Monday
    expect(label(local(2026, 9, 20))).toBe('last week') // Sunday
    expect(label(local(2026, 9, 14))).toBe('last week') // last Monday
    expect(label(local(2026, 9, 13))).toBe('this month')
    expect(label(local(2026, 9, 1))).toBe('this month')
  })

  it('names months of the past year, then years', () => {
    expect(label(local(2026, 8, 31))).toBe('august')
    expect(label(local(2026, 1, 1))).toBe('january')
    expect(label(local(2025, 12, 25))).toBe('december 2025')
    expect(label(local(2025, 10, 1))).toBe('october 2025') // 11 months back is still a month
    expect(label(local(2025, 9, 30))).toBe('2025')
    expect(label(local(2019, 3, 3))).toBe('2019')
  })

  it('keeps an unparsable date in its own group', () => {
    expect(label('not a date')).toBe('undated')
  })

  it('is lowercase interface text', () => {
    for (const iso of [local(2026, 9, 23), local(2026, 9, 21), local(2026, 3, 3), local(2025, 11, 3)]) expect(label(iso)).toBe(label(iso).toLowerCase())
  })
})

describe('groupByDate', () => {
  type Row = { id: string; at: string }
  const rows: Row[] = [
    { id: 'bookmarked-old', at: local(2025, 2, 2) }, // a bookmarked note sorts first but belongs to 2025
    { id: 'today-a', at: local(2026, 9, 23, 11) },
    { id: 'today-b', at: local(2026, 9, 23, 10) },
    { id: 'yesterday', at: local(2026, 9, 22) },
    { id: 'august', at: local(2026, 8, 5) },
    { id: 'old', at: local(2025, 5, 5) },
  ]

  it('orders groups newest first and keeps row order inside a group', () => {
    const groups = groupByDate(rows, (r) => r.at, now)
    expect(groups.map((g) => g.label)).toEqual(['today', 'yesterday', 'august', '2025'])
    expect(groups.map((g) => g.items.map((r) => r.id))).toEqual([['today-a', 'today-b'], ['yesterday'], ['august'], ['bookmarked-old', 'old']])
  })

  it('gives every group a stable key', () => {
    expect(groupByDate(rows, (r) => r.at, now).map((g) => g.key)).toEqual(['today', 'yesterday', 'month:2026-8', 'year:2025'])
  })

  it('returns nothing for nothing', () => {
    expect(groupByDate([], () => '', now)).toEqual([])
  })
})

describe('plural', () => {
  it('never says "1 notes"', () => {
    expect(plural(1, 'note')).toBe('1 note')
    expect(plural(0, 'note')).toBe('0 notes')
    expect(plural(12, 'note')).toBe('12 notes')
  })
})
