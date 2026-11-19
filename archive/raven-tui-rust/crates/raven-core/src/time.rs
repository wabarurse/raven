//! `Date.prototype.toISOString()` for a Unix time in milliseconds, so stored timestamps sort and
//! compare exactly like the ones the TypeScript clients write.

/// `1970-01-01T00:00:00.000Z` for 0. Always UTC, always three fraction digits.
pub fn iso_from_millis(ms: i64) -> String {
    let days = ms.div_euclid(86_400_000);
    let rem = ms.rem_euclid(86_400_000);
    let (year, month, day) = civil_from_days(days);
    let (hour, minute, second, milli) = (rem / 3_600_000, rem / 60_000 % 60, rem / 1000 % 60, rem % 1000);
    format!("{year:04}-{month:02}-{day:02}T{hour:02}:{minute:02}:{second:02}.{milli:03}Z")
}

/// Days since 1970-01-01 → (year, month, day) in the proleptic Gregorian calendar.
fn civil_from_days(days: i64) -> (i64, i64, i64) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    (yoe + era * 400 + i64::from(month <= 2), month, day)
}

/// (year, month 1–12, day) → days since 1970-01-01. Months and days out of range roll over the way
/// JavaScript's `new Date(year, month, day)` rolls them (month 13 is next January, day 0 the last of
/// the month before).
pub fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let year = year + (month - 1).div_euclid(12);
    let month = (month - 1).rem_euclid(12) + 1;
    let y = if month <= 2 { year - 1 } else { year };
    let era = y.div_euclid(400);
    let yoe = y.rem_euclid(400);
    let mp = if month > 2 { month - 3 } else { month + 9 };
    let doy = (153 * mp + 2) / 5;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468 + (day - 1)
}

const DAY_MS: i64 = 86_400_000;

/// Where the wall clock is: the one thing `Date`'s local getters need that pure code cannot read.
/// The app hands in the system's zone; tests hand in a fixed one.
pub trait Zone {
    /// Milliseconds to add to a UTC instant to get the wall clock at that instant.
    fn offset_ms(&self, utc_ms: i64) -> i64;
}

/// A zone without daylight saving: UTC is `FixedZone(0)`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FixedZone(pub i64);

impl Zone for FixedZone {
    fn offset_ms(&self, _utc_ms: i64) -> i64 {
        self.0
    }
}

impl<F: Fn(i64) -> i64> Zone for F {
    fn offset_ms(&self, utc_ms: i64) -> i64 {
        self(utc_ms)
    }
}

/// A calendar date as `Date`'s local getters report it. `month` is 1–12 (`getMonth() + 1`),
/// `weekday` is `getDay()`: 0 is Sunday.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LocalDate {
    pub year: i64,
    pub month: i64,
    pub day: i64,
    pub weekday: i64,
}

/// `getFullYear()`, `getMonth() + 1`, `getDate()` and `getDay()` of `new Date(utc_ms)`.
pub fn local_date(zone: &dyn Zone, utc_ms: i64) -> LocalDate {
    let days = (utc_ms + zone.offset_ms(utc_ms)).div_euclid(DAY_MS);
    let (year, month, day) = civil_from_days(days);
    LocalDate { year, month, day, weekday: (days + 4).rem_euclid(7) }
}

/// `new Date(year, month - 1, day).getTime()`: local midnight of a calendar date, with the same
/// roll-over for out-of-range months and days.
pub fn local_midnight(zone: &dyn Zone, year: i64, month: i64, day: i64) -> i64 {
    local_to_utc(zone, days_from_civil(year, month, day) * DAY_MS)
}

/// A wall-clock time → the instant. A time the clocks skip or repeat is read with the offset in
/// force before the change, as ECMAScript does.
pub fn local_to_utc(zone: &dyn Zone, local_ms: i64) -> i64 {
    let before = zone.offset_ms(local_ms - DAY_MS);
    let after = zone.offset_ms(local_ms + DAY_MS);
    if before == after {
        return local_ms - before;
    }
    let (early, late) = (local_ms - before, local_ms - after);
    if zone.offset_ms(early) != before && zone.offset_ms(late) == after { late } else { early }
}

/// `new Date(text).getTime()` for the ISO forms the apps and the server write: a date
/// (`2026`, `2026-09`, `2026-09-23`, read as UTC) or a date and time (`T` or a space between,
/// seconds and fraction optional) ending in `Z`, `±HH:MM`, `±HHMM` or nothing (local time).
/// Anything else is `None` — JavaScript's `NaN`. The engine's fallback parser for free-form
/// dates ("Sep 23 2026") is not ported; a stored timestamp never has that shape.
pub fn parse_iso(text: &str, zone: &dyn Zone) -> Option<i64> {
    let bytes = text.as_bytes();
    let mut at = 0;
    let year = digits(bytes, &mut at, 4)?;
    let mut month = 1;
    let mut day = 1;
    if eat(bytes, &mut at, b"-") {
        month = digits(bytes, &mut at, 2)?;
        if eat(bytes, &mut at, b"-") {
            day = digits(bytes, &mut at, 2)?;
        }
    }
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        return None;
    }
    let date = days_from_civil(year, month, day) * DAY_MS;
    if at == bytes.len() {
        return Some(date);
    }
    if !eat(bytes, &mut at, b"T") && !eat(bytes, &mut at, b"t") && !eat(bytes, &mut at, b" ") {
        return None;
    }
    let hour = digits(bytes, &mut at, 2)?;
    if !eat(bytes, &mut at, b":") {
        return None;
    }
    let minute = digits(bytes, &mut at, 2)?;
    let mut second = 0;
    let mut milli = 0;
    if eat(bytes, &mut at, b":") {
        second = digits(bytes, &mut at, 2)?;
        if eat(bytes, &mut at, b".") {
            let start = at;
            while at < bytes.len() && bytes[at].is_ascii_digit() {
                if at - start < 3 {
                    milli = milli * 10 + i64::from(bytes[at] - b'0');
                }
                at += 1;
            }
            match at - start {
                0 => return None,
                1 => milli *= 100,
                2 => milli *= 10,
                _ => {}
            }
        }
    }
    let whole_day = hour == 24 && minute == 0 && second == 0 && milli == 0;
    if (hour > 23 && !whole_day) || minute > 59 || second > 59 {
        return None;
    }
    let time = date + hour * 3_600_000 + minute * 60_000 + second * 1000 + milli;
    if at == bytes.len() {
        return Some(local_to_utc(zone, time));
    }
    if (eat(bytes, &mut at, b"Z") || eat(bytes, &mut at, b"z")) && at == bytes.len() {
        return Some(time);
    }
    let sign = match bytes.get(at) {
        Some(b'+') => 1,
        Some(b'-') => -1,
        _ => return None,
    };
    at += 1;
    let offset_hour = digits(bytes, &mut at, 2)?;
    eat(bytes, &mut at, b":");
    let offset_minute = digits(bytes, &mut at, 2)?;
    if at != bytes.len() || offset_hour > 23 || offset_minute > 59 {
        return None;
    }
    Some(time - sign * (offset_hour * 3_600_000 + offset_minute * 60_000))
}

fn digits(bytes: &[u8], at: &mut usize, count: usize) -> Option<i64> {
    let slice = bytes.get(*at..*at + count)?;
    if !slice.iter().all(u8::is_ascii_digit) {
        return None;
    }
    *at += count;
    Some(slice.iter().fold(0, |value, digit| value * 10 + i64::from(digit - b'0')))
}

fn eat(bytes: &[u8], at: &mut usize, token: &[u8]) -> bool {
    let found = bytes[*at..].starts_with(token);
    if found {
        *at += token.len();
    }
    found
}

#[cfg(test)]
mod tests {
    use super::iso_from_millis;

    #[test]
    fn matches_javascript_to_iso_string() {
        // Values from `new Date(ms).toISOString()` in node 24.
        assert_eq!(iso_from_millis(0), "1970-01-01T00:00:00.000Z");
        assert_eq!(iso_from_millis(1_794_535_978_898), "2026-11-13T02:12:58.898Z");
        assert_eq!(iso_from_millis(951_782_400_000), "2000-02-29T00:00:00.000Z");
        assert_eq!(iso_from_millis(1_709_251_199_999), "2024-02-29T23:59:59.999Z");
        assert_eq!(iso_from_millis(-1), "1969-12-31T23:59:59.999Z");
        assert_eq!(iso_from_millis(4_102_444_800_000), "2100-01-01T00:00:00.000Z");
    }
}
