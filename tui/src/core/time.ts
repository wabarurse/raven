const DAY_MS = 86_400_000;

function divEuclid(a: number, b: number): number {
  return Math.floor(a / b);
}

function remEuclid(a: number, b: number): number {
  return a - Math.floor(a / b) * b;
}

function pad(n: number, width: number): string {
  return String(n).padStart(width, "0");
}

export function isoFromMillis(ms: number): string {
  const days = divEuclid(ms, DAY_MS);
  const rem = remEuclid(ms, DAY_MS);
  const [year, month, day] = civilFromDays(days);
  const hour = Math.floor(rem / 3_600_000);
  const minute = Math.floor(rem / 60_000) % 60;
  const second = Math.floor(rem / 1000) % 60;
  const milli = rem % 1000;
  return `${pad(year, 4)}-${pad(month, 2)}-${pad(day, 2)}T${pad(hour, 2)}:${pad(minute, 2)}:${pad(second, 2)}.${pad(milli, 3)}Z`;
}

function civilFromDays(days: number): [number, number, number] {
  const z = days + 719_468;
  const era = divEuclid(z, 146_097);
  const doe = remEuclid(z, 146_097);
  const yoe = Math.trunc((doe - Math.trunc(doe / 1460) + Math.trunc(doe / 36_524) - Math.trunc(doe / 146_096)) / 365);
  const doy = doe - (365 * yoe + Math.trunc(yoe / 4) - Math.trunc(yoe / 100));
  const mp = Math.trunc((5 * doy + 2) / 153);
  const day = doy - Math.trunc((153 * mp + 2) / 5) + 1;
  const month = mp < 10 ? mp + 3 : mp - 9;
  return [yoe + era * 400 + (month <= 2 ? 1 : 0), month, day];
}

export function daysFromCivil(yearIn: number, monthIn: number, day: number): number {
  const year = yearIn + divEuclid(monthIn - 1, 12);
  const month = remEuclid(monthIn - 1, 12) + 1;
  const y = month <= 2 ? year - 1 : year;
  const era = divEuclid(y, 400);
  const yoe = remEuclid(y, 400);
  const mp = month > 2 ? month - 3 : month + 9;
  const doy = Math.trunc((153 * mp + 2) / 5);
  const doe = yoe * 365 + Math.trunc(yoe / 4) - Math.trunc(yoe / 100) + doy;
  return era * 146_097 + doe - 719_468 + (day - 1);
}

export type Zone = (utcMs: number) => number;

export const UTC: Zone = () => 0;

export function systemZone(utcMs: number): number {
  return -new Date(utcMs).getTimezoneOffset() * 60_000;
}

export type LocalDate = { year: number; month: number; day: number; weekday: number };

export function localDate(zone: Zone, utcMs: number): LocalDate {
  const days = divEuclid(utcMs + zone(utcMs), DAY_MS);
  const [year, month, day] = civilFromDays(days);
  return { year, month, day, weekday: remEuclid(days + 4, 7) };
}

export function localMidnight(zone: Zone, year: number, month: number, day: number): number {
  return localToUtc(zone, daysFromCivil(year, month, day) * DAY_MS);
}

export function localToUtc(zone: Zone, localMs: number): number {
  const before = zone(localMs - DAY_MS);
  const after = zone(localMs + DAY_MS);
  if (before === after) {
    return localMs - before;
  }
  const early = localMs - before;
  const late = localMs - after;
  return zone(early) !== before && zone(late) === after ? late : early;
}

type Cursor = { at: number };

function digits(text: string, cur: Cursor, count: number): number | null {
  const slice = text.slice(cur.at, cur.at + count);
  if (slice.length !== count || !/^[0-9]+$/.test(slice)) {
    return null;
  }
  cur.at += count;
  return Number(slice);
}

function eat(text: string, cur: Cursor, token: string): boolean {
  const found = text.startsWith(token, cur.at);
  if (found) {
    cur.at += token.length;
  }
  return found;
}

export function parseIso(textIn: string, zone: Zone): number | null {
  const text = Buffer.from(textIn, "utf8").toString("latin1");
  const cur: Cursor = { at: 0 };
  const year = digits(text, cur, 4);
  if (year === null) {
    return null;
  }
  let month = 1;
  let day = 1;
  if (eat(text, cur, "-")) {
    const m = digits(text, cur, 2);
    if (m === null) {
      return null;
    }
    month = m;
    if (eat(text, cur, "-")) {
      const d = digits(text, cur, 2);
      if (d === null) {
        return null;
      }
      day = d;
    }
  }
  if (month < 1 || month > 12 || day < 1 || day > 31) {
    return null;
  }
  const date = daysFromCivil(year, month, day) * DAY_MS;
  if (cur.at === text.length) {
    return date;
  }
  if (!eat(text, cur, "T") && !eat(text, cur, "t") && !eat(text, cur, " ")) {
    return null;
  }
  return parseTime(text, cur, date, zone);
}

function parseTime(text: string, cur: Cursor, date: number, zone: Zone): number | null {
  const hour = digits(text, cur, 2);
  if (hour === null || !eat(text, cur, ":")) {
    return null;
  }
  const minute = digits(text, cur, 2);
  if (minute === null) {
    return null;
  }
  let second = 0;
  let milli = 0;
  if (eat(text, cur, ":")) {
    const s = digits(text, cur, 2);
    if (s === null) {
      return null;
    }
    second = s;
    if (eat(text, cur, ".")) {
      const start = cur.at;
      while (cur.at < text.length && /[0-9]/.test(text.charAt(cur.at))) {
        if (cur.at - start < 3) {
          milli = milli * 10 + Number(text.charAt(cur.at));
        }
        cur.at += 1;
      }
      const n = cur.at - start;
      if (n === 0) {
        return null;
      }
      if (n === 1) {
        milli *= 100;
      } else if (n === 2) {
        milli *= 10;
      }
    }
  }
  const wholeDay = hour === 24 && minute === 0 && second === 0 && milli === 0;
  if ((hour > 23 && !wholeDay) || minute > 59 || second > 59) {
    return null;
  }
  const time = date + hour * 3_600_000 + minute * 60_000 + second * 1000 + milli;
  if (cur.at === text.length) {
    return localToUtc(zone, time);
  }
  if ((eat(text, cur, "Z") || eat(text, cur, "z")) && cur.at === text.length) {
    return time;
  }
  const signChar = text.charAt(cur.at);
  if (signChar !== "+" && signChar !== "-") {
    return null;
  }
  const sign = signChar === "+" ? 1 : -1;
  cur.at += 1;
  const offsetHour = digits(text, cur, 2);
  if (offsetHour === null) {
    return null;
  }
  eat(text, cur, ":");
  const offsetMinute = digits(text, cur, 2);
  if (offsetMinute === null || cur.at !== text.length || offsetHour > 23 || offsetMinute > 59) {
    return null;
  }
  return time - sign * (offsetHour * 3_600_000 + offsetMinute * 60_000);
}
