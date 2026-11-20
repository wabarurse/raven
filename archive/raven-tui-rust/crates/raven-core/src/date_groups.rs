//! The explorer's date groups — a port of `shared/notesEngine/src/dateGroups.ts` (WAB-252). When
//! the list is sorted by a time its rows fold under "today", "yesterday", "this week", "last
//! week", "this month", then one group per month of the past year and one per year further back.
//! Labels are lowercase interface text.

use crate::time::{Zone, local_date, local_midnight, parse_iso};

const MONTHS: [&str; 12] = [
    "january",
    "february",
    "march",
    "april",
    "may",
    "june",
    "july",
    "august",
    "september",
    "october",
    "november",
    "december",
];

/// The group a timestamp belongs to. `start` is the instant the group begins, in Unix
/// milliseconds; `None` is the TypeScript's `-Infinity`, the "undated" group, which sorts last.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Bucket {
    pub key: String,
    pub label: String,
    pub start: Option<i64>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DateGroup<T> {
    pub key: String,
    pub label: String,
    pub items: Vec<T>,
}

/// The group an ISO timestamp belongs to, relative to `now_ms` in `zone`'s local time. A future
/// date counts as today. Weeks start on Monday.
pub fn date_bucket(iso: &str, now_ms: i64, zone: &dyn Zone) -> Bucket {
    let Some(at) = parse_iso(iso, zone) else {
        return Bucket { key: "undated".into(), label: "undated".into(), start: None };
    };
    let now = local_date(zone, now_ms);
    let monday = now.day - (now.weekday + 6) % 7;
    let named = [
        ("today", local_midnight(zone, now.year, now.month, now.day)),
        ("yesterday", local_midnight(zone, now.year, now.month, now.day - 1)),
        ("this week", local_midnight(zone, now.year, now.month, monday)),
        ("last week", local_midnight(zone, now.year, now.month, monday - 7)),
        ("this month", local_midnight(zone, now.year, now.month, 1)),
    ];
    for (label, start) in named {
        if at >= start {
            return Bucket { key: label.into(), label: label.into(), start: Some(start) };
        }
    }
    let when = local_date(zone, at);
    if at >= local_midnight(zone, now.year, now.month - 11, 1) {
        let month = MONTHS[(when.month - 1) as usize];
        let label = if when.year == now.year { month.to_string() } else { format!("{month} {}", when.year) };
        let start = local_midnight(zone, when.year, when.month, 1);
        return Bucket { key: format!("month:{}-{}", when.year, when.month), label, start: Some(start) };
    }
    Bucket {
        key: format!("year:{}", when.year),
        label: when.year.to_string(),
        start: Some(local_midnight(zone, when.year, 1, 1)),
    }
}

/// Fold `items` into date groups, newest group first. Items keep their given order inside a
/// group (so a bookmarked note still leads its group).
pub fn group_by_date<T>(
    items: impl IntoIterator<Item = T>,
    date: impl Fn(&T) -> &str,
    now_ms: i64,
    zone: &dyn Zone,
) -> Vec<DateGroup<T>> {
    let mut groups: Vec<(Option<i64>, DateGroup<T>)> = Vec::new();
    for item in items {
        let bucket = date_bucket(date(&item), now_ms, zone);
        match groups.iter_mut().find(|(_, group)| group.key == bucket.key) {
            Some((_, group)) => group.items.push(item),
            None => groups
                .push((bucket.start, DateGroup { key: bucket.key, label: bucket.label, items: vec![item] })),
        }
    }
    // `Array.prototype.sort` is stable, and so is this: equal starts keep first-seen order.
    groups.sort_by_key(|group| std::cmp::Reverse(group.0));
    groups.into_iter().map(|(_, group)| group).collect()
}

/// "1 note", "3 notes": a count with its noun, never "1 notes".
pub fn plural(count: usize, noun: &str) -> String {
    format!("{count} {noun}{}", if count == 1 { "" } else { "s" })
}

#[cfg(test)]
mod tests {
    use serde_json::Value;

    use super::*;
    use crate::testing::zone;

    fn golden() -> Value {
        serde_json::from_str(include_str!("../../../../../tui/golden/expected/dateGroups.json")).expect("golden parses")
    }

    #[test]
    fn buckets_match_the_typescript() {
        let golden = golden();
        let cases = golden["bucket"].as_array().expect("bucket cases");
        assert!(cases.len() >= 60, "{} bucket cases", cases.len());
        for case in cases {
            let zone = zone(case["tz"].as_str().expect("tz"));
            let now = case["now"].as_i64().expect("now");
            let iso = case["iso"].as_str().expect("iso");
            let got = date_bucket(iso, now, &*zone);
            let expected = &case["result"];
            assert_eq!(
                (got.key.as_str(), got.label.as_str(), got.start),
                (
                    expected["key"].as_str().unwrap(),
                    expected["label"].as_str().unwrap(),
                    expected["start"].as_i64()
                ),
                "{case}"
            );
        }
    }

    #[test]
    fn groups_match_the_typescript() {
        let golden = golden();
        let cases = golden["group"].as_array().expect("group cases");
        assert!(cases.len() >= 4, "{} group cases", cases.len());
        for case in cases {
            let zone = zone(case["tz"].as_str().expect("tz"));
            let now = case["now"].as_i64().expect("now");
            let rows: Vec<(&str, &str)> = case["rows"]
                .as_array()
                .expect("rows")
                .iter()
                .map(|row| (row["id"].as_str().unwrap(), row["at"].as_str().unwrap()))
                .collect();
            let got: Vec<Value> = group_by_date(rows, |row| row.1, now, &*zone)
                .into_iter()
                .map(|group| {
                    serde_json::json!({
                        "key": group.key,
                        "label": group.label,
                        "items": group.items.iter().map(|row| row.0).collect::<Vec<_>>(),
                    })
                })
                .collect();
            assert_eq!(Value::Array(got), case["result"], "{}", case["name"]);
        }
    }

    #[test]
    fn plural_matches_the_typescript() {
        let golden = golden();
        let cases = golden["plural"].as_array().expect("plural cases");
        assert!(cases.len() >= 4);
        for case in cases {
            let count = case["count"].as_u64().unwrap() as usize;
            assert_eq!(plural(count, case["noun"].as_str().unwrap()), case["result"].as_str().unwrap());
        }
    }
}
