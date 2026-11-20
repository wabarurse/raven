//! What a refine may have lost or made up: `refineReport`, `refineSummary`, `copiedShare`,
//! `inventedContent`.

use serde::Serialize;

use super::js::{fancy_re, is_space, re};

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct RefineReport {
    /// Links, embeds, URLs, tags, code and numbers from the original that the refined text lost.
    pub missing: Vec<String>,
    /// Share (0–1) of the original's words still present, allowing for fixed typos.
    pub coverage: f64,
}

re!(WIKI, r"!?\[\[[^\]\n]+\]\]");
re!(URL, r"https?://[^\s)>\]]+");
re!(CODE, r"`[^`\n]+`");
fancy_re!(TAG, r"(?<![\p{L}\p{N}_/#])#[\p{L}][\p{L}\p{N}_/-]*");
fancy_re!(NUMBER, r"(?<![\p{L}\p{N}.])\d+(?:[.,:/]\d+)*(?![\p{L}\p{N}])");
re!(ID, r"(?-u:\b)[A-Za-z][A-Za-z0-9]*_[A-Za-z0-9]{8,}(?-u:\b)");
re!(REPORT_WORD, r"[\p{L}\p{N}']+");

/// Below this share of the original's words, the review asks the user to check before keeping.
/// Low on purpose: rewording is welcome, only a gutted note is not.
pub const REFINE_MIN_COVERAGE: f64 = 0.6;

/// The line the "Refined" bar shows when something may have gone missing.
pub fn refine_summary(report: &RefineReport) -> String {
    let missing = report.missing.len();
    if missing > 0 {
        let first: Vec<&str> = report.missing.iter().take(3).map(String::as_str).collect();
        return format!(
            "{missing} item{} may be missing: {}{}",
            if missing == 1 { "" } else { "s" },
            first.join(", "),
            if missing > 3 { "…" } else { "" }
        );
    }
    if report.coverage >= REFINE_MIN_COVERAGE {
        return "organized · spelling fixed · links and numbers kept".to_owned();
    }
    let kept = (report.coverage * 100.0).round();
    format!("only {kept}% of the original wording is left — check nothing important was lost")
}

/// Whether the review should warn: something protected went missing, or too many words did.
pub fn refine_needs_check(report: &RefineReport) -> bool {
    !report.missing.is_empty() || report.coverage < REFINE_MIN_COVERAGE
}

/// Words of four UTF-16 units or more, lowercased, as UTF-16 (the original compares units).
fn words(text: &str) -> Vec<Vec<u16>> {
    let lower = text.to_lowercase();
    REPORT_WORD
        .find_iter(&lower)
        .map(|word| word.as_str().encode_utf16().collect::<Vec<u16>>())
        .filter(|word| word.len() >= 4)
        .collect()
}

/// What a refine run may have dropped — shown before the user keeps it.
pub fn refine_report(original: &str, refined: &str) -> RefineReport {
    let mut missing: Vec<String> = Vec::new();
    let mut found: Vec<&str> = Vec::new();
    found.extend(WIKI.find_iter(original).map(|m| m.as_str()));
    found.extend(URL.find_iter(original).map(|m| m.as_str()));
    found.extend(CODE.find_iter(original).map(|m| m.as_str()));
    found.extend(TAG.find_iter(original).map_while(Result::ok).map(|m| m.as_str()));
    found.extend(NUMBER.find_iter(original).map_while(Result::ok).map(|m| m.as_str()));
    found.extend(ID.find_iter(original).map(|m| m.as_str()));
    for token in found {
        let token = token.trim_end_matches(['.', ',', ';', ':', '!', '?']);
        if !token.is_empty() && !refined.contains(token) && !missing.iter().any(|seen| seen == token) {
            missing.push(token.to_owned());
        }
    }
    let source = words(original);
    if source.is_empty() {
        return RefineReport { missing, coverage: 1.0 };
    }
    let mut target: Vec<Vec<u16>> = Vec::new();
    for word in words(refined) {
        if !target.contains(&word) {
            target.push(word);
        }
    }
    let kept = source
        .iter()
        .filter(|word| {
            target.contains(word)
                || target.iter().any(|other| {
                    other.len().abs_diff(word.len()) <= 2
                        && other[0] == word[0]
                        && edit_distance(other, word) <= if word.len() >= 6 { 2 } else { 1 }
                })
        })
        .count();
    RefineReport { missing, coverage: kept as f64 / source.len() as f64 }
}

fn edit_distance(a: &[u16], b: &[u16]) -> usize {
    let mut previous: Vec<usize> = (0..=b.len()).collect();
    for (i, unit) in a.iter().enumerate() {
        let mut row = Vec::with_capacity(b.len() + 1);
        row.push(i + 1);
        for (j, other) in b.iter().enumerate() {
            let swap = previous[j] + usize::from(unit != other);
            row.push((previous[j + 1] + 1).min(row[j] + 1).min(swap));
        }
        previous = row;
    }
    previous[b.len()]
}

/// `text.split(/\s+/).filter(Boolean)`.
fn split_words(text: &str) -> impl Iterator<Item = &str> {
    text.split(is_space).filter(|word| !word.is_empty())
}

/// Share (0–1) of the original's 6-word runs that appear verbatim — casing and typos included —
/// in the output. A model that echoes rough notes back unedited scores near 1; a real edit
/// fixes capitals and spelling as it goes.
pub fn copied_share(original: &str, output: &str) -> f64 {
    let words: Vec<&str> = split_words(original).collect();
    if words.len() < 12 {
        return 0.0;
    }
    // `output.replace(/\s+/g, ' ')`.
    let mut flat = String::with_capacity(output.len());
    let mut in_space = false;
    for c in output.chars() {
        if is_space(c) {
            if !in_space {
                flat.push(' ');
            }
            in_space = true;
        } else {
            flat.push(c);
            in_space = false;
        }
    }
    let mut runs = 0_u32;
    let mut copied = 0_u32;
    let mut at = 0;
    while at + 6 <= words.len() {
        runs += 1;
        if flat.contains(&words[at..at + 6].join(" ")) {
            copied += 1;
        }
        at += 3;
    }
    if runs == 0 { 0.0 } else { f64::from(copied) / f64::from(runs) }
}

// `/…/gi` without the `u` flag folds ASCII letters only, so the cases are written out.
fancy_re!(
    PLACEHOLDER,
    r"\[(?:[Ii][Nn][Ss][Ee][Rr][Tt]|[Aa][Dd][Dd]|[Yy][Oo][Uu][Rr]|[Ee][Xx][Aa][Mm][Pp][Ll][Ee]|[Tt][Oo][Dd][Oo]|[Tt][Bb][Dd])[^\]\n]*\]|\[[A-Za-z][A-Za-z ]{2,30}\](?!\()"
);

re!(LETTER_OR_DIGIT, r"[\p{L}\p{N}]");

fn count_words(text: &str) -> usize {
    split_words(text).filter(|word| LETTER_OR_DIGIT.is_match(word)).count()
}

/// Signs the model made things up instead of organizing: template placeholders ("[Insert stats
/// here]", "[Total Runs]") the author never wrote, or an answer far longer than the note
/// (padding, examples, advice).
pub fn invented_content(original: &str, output: &str) -> bool {
    // A bare link the author never wrote. A linked phrase is unwrapped in polish_markdown instead.
    if URL.find_iter(output).any(|link| !original.contains(link.as_str())) {
        return true;
    }
    let placeholder =
        PLACEHOLDER.find_iter(output).map_while(Result::ok).any(|found| !original.contains(found.as_str()));
    let source = count_words(original);
    // Structure costs words, so only a real essay around the note counts as invented.
    placeholder || (source >= 8 && count_words(output) > (3 * source).max(source + 60))
}
