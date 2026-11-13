//! Helpers the golden tests share. Compiled for tests only.

use crate::time::{FixedZone, Zone, days_from_civil};

/// The zones the golden generator runs under (`process.env.TZ`), without a time-zone database:
/// two fixed offsets and the United States rule in force since 2007 for New York.
pub fn zone(name: &str) -> Box<dyn Zone> {
    match name {
        "UTC" => Box::new(FixedZone(0)),
        "Asia/Kolkata" => Box::new(FixedZone(19_800_000)),
        "America/New_York" => Box::new(new_york),
        other => panic!("no test zone for {other}"),
    }
}

/// Daylight time runs from the second Sunday of March, 02:00 EST, to the first Sunday of
/// November, 02:00 EDT.
fn new_york(utc_ms: i64) -> i64 {
    const HOUR: i64 = 3_600_000;
    let year = crate::time::local_date(&FixedZone(0), utc_ms).year;
    let sunday_on_or_after = |month: i64, day: i64| {
        let days = days_from_civil(year, month, day);
        days + (7 - (days + 4).rem_euclid(7)) % 7
    };
    let start = sunday_on_or_after(3, 8) * 24 * HOUR + 7 * HOUR;
    let end = sunday_on_or_after(11, 1) * 24 * HOUR + 6 * HOUR;
    if (start..end).contains(&utc_ms) { -4 * HOUR } else { -5 * HOUR }
}
