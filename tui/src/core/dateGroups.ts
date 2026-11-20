import { localDate, localMidnight, parseIso, type Zone } from "./time";

const MONTHS = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"];

export type Bucket = { key: string; label: string; start: number | null };

export type DateGroup<T> = { key: string; label: string; items: T[] };

export function dateBucket(iso: string, nowMs: number, zone: Zone): Bucket {
  const at = parseIso(iso, zone);
  if (at === null) {
    return { key: "undated", label: "undated", start: null };
  }
  const now = localDate(zone, nowMs);
  const monday = now.day - ((now.weekday + 6) % 7);
  const named: [string, number][] = [
    ["today", localMidnight(zone, now.year, now.month, now.day)],
    ["yesterday", localMidnight(zone, now.year, now.month, now.day - 1)],
    ["this week", localMidnight(zone, now.year, now.month, monday)],
    ["last week", localMidnight(zone, now.year, now.month, monday - 7)],
    ["this month", localMidnight(zone, now.year, now.month, 1)],
  ];
  for (const [label, start] of named) {
    if (at >= start) {
      return { key: label, label, start };
    }
  }
  const when = localDate(zone, at);
  if (at >= localMidnight(zone, now.year, now.month - 11, 1)) {
    const month = MONTHS[when.month - 1] ?? "";
    const label = when.year === now.year ? month : `${month} ${when.year}`;
    return { key: `month:${when.year}-${when.month}`, label, start: localMidnight(zone, when.year, when.month, 1) };
  }
  return { key: `year:${when.year}`, label: String(when.year), start: localMidnight(zone, when.year, 1, 1) };
}

export function groupByDate<T>(items: Iterable<T>, date: (item: T) => string, nowMs: number, zone: Zone): DateGroup<T>[] {
  const groups: [number | null, DateGroup<T>][] = [];
  for (const item of items) {
    const bucket = dateBucket(date(item), nowMs, zone);
    const found = groups.find(([, g]) => g.key === bucket.key);
    if (found !== undefined) {
      found[1].items.push(item);
    } else {
      groups.push([bucket.start, { key: bucket.key, label: bucket.label, items: [item] }]);
    }
  }
  const rank = (s: number | null): number => (s === null ? Number.NEGATIVE_INFINITY : s);
  groups.sort((a, b) => rank(b[0]) - rank(a[0]));
  return groups.map(([, g]) => g);
}

export function plural(count: number, noun: string): string {
  return `${count} ${noun}${count === 1 ? "" : "s"}`;
}
