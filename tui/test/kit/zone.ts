import { daysFromCivil, localDate, UTC, type Zone } from "../../src/core/time";

const HOUR = 3_600_000;

function newYork(utcMs: number): number {
  const year = localDate(UTC, utcMs).year;
  const sundayOnOrAfter = (month: number, day: number): number => {
    const days = daysFromCivil(year, month, day);
    return days + ((7 - (((days + 4) % 7) + 7) % 7) % 7);
  };
  const start = sundayOnOrAfter(3, 8) * 24 * HOUR + 7 * HOUR;
  const end = sundayOnOrAfter(11, 1) * 24 * HOUR + 6 * HOUR;
  return utcMs >= start && utcMs < end ? -4 * HOUR : -5 * HOUR;
}

export function zone(name: string): Zone {
  if (name === "UTC") {
    return UTC;
  }
  if (name === "Asia/Kolkata") {
    return () => 19_800_000;
  }
  if (name === "America/New_York") {
    return newYork;
  }
  throw new Error(`no test zone for ${name}`);
}
