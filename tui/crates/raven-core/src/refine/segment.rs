//! `segmentForRefine`: the pieces of a note the model sees.

use serde::Serialize;

use super::js::{is_blank, is_space, len16, re, trim};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum SegmentKind {
    Text,
    Verbatim,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct RefineSegment {
    pub kind: SegmentKind,
    pub text: String,
}

/// `/^\s{0,3}(`{3,}|~{3,})/`: the fence character and the length of its run.
pub(crate) fn fence_open(line: &str) -> Option<(char, usize)> {
    let indent = line.chars().take_while(|c| is_space(*c)).count();
    if indent > 3 {
        return None;
    }
    let mut rest = line.chars().skip(indent);
    let mark = rest.next().filter(|c| matches!(c, '`' | '~'))?;
    let run = 1 + rest.take_while(|c| *c == mark).count();
    (run >= 3).then_some((mark, run))
}

/// The line that closes a fence opened with `run` of `mark`: at least as many, then nothing.
fn fence_close(line: &str, mark: char, run: usize) -> bool {
    let indent = line.chars().take_while(|c| is_space(*c)).count();
    if indent > 3 {
        return false;
    }
    let rest: Vec<char> = line.chars().skip(indent).collect();
    let length = rest.iter().take_while(|c| **c == mark).count();
    length >= run && rest[length..].iter().all(|c| is_space(*c))
}

/// Splits a note into the pieces the model sees. Front matter and fenced code blocks pass
/// through untouched (`verbatim`); the prose between them is packed paragraph by paragraph
/// into chunks of at most `max_chars`.
pub fn segment_for_refine(markdown: &str, max_chars: usize) -> Vec<RefineSegment> {
    let normalised = markdown.replace("\r\n", "\n").replace('\r', "\n");
    let lines: Vec<&str> = normalised.split('\n').collect();
    let mut segments = Vec::new();
    let mut prose: Vec<&str> = Vec::new();
    fn flush(prose: &mut Vec<&str>, segments: &mut Vec<RefineSegment>, max_chars: usize) {
        for chunk in pack_paragraphs(&prose.join("\n"), max_chars) {
            segments.push(RefineSegment { kind: SegmentKind::Text, text: chunk });
        }
        prose.clear();
    }
    let verbatim = |lines: &[&str]| RefineSegment { kind: SegmentKind::Verbatim, text: lines.join("\n") };

    let mut at = 0;
    if lines[0] == "---"
        && let Some(end) = lines.iter().skip(1).position(|line| *line == "---").map(|found| found + 1)
    {
        segments.push(verbatim(&lines[..=end]));
        at = end + 1;
    }
    while at < lines.len() {
        let Some((mark, run)) = fence_open(lines[at]) else {
            prose.push(lines[at]);
            at += 1;
            continue;
        };
        flush(&mut prose, &mut segments, max_chars);
        let mut end = at + 1;
        while end < lines.len() && !fence_close(lines[end], mark, run) {
            end += 1;
        }
        segments.push(verbatim(&lines[at..(end + 1).min(lines.len())]));
        at = end + 1;
    }
    flush(&mut prose, &mut segments, max_chars);
    segments
}

re!(PARAGRAPH_BREAK, r"\n\s*\n");

fn pack_paragraphs(text: &str, max_chars: usize) -> Vec<String> {
    let mut chunks = Vec::new();
    let mut current = String::new();
    let pieces = PARAGRAPH_BREAK
        .split(text)
        .map(trim)
        .filter(|piece| !piece.is_empty())
        .flat_map(|piece| split_long(piece, max_chars));
    for piece in pieces {
        if !current.is_empty() && len16(&current) + 2 + len16(&piece) > max_chars {
            chunks.push(std::mem::take(&mut current));
        }
        if !current.is_empty() {
            current.push_str("\n\n");
        }
        current.push_str(&piece);
    }
    if !current.is_empty() {
        chunks.push(current);
    }
    chunks
}

/// `paragraph.split(/(?<=[.!?])\s+/)`: cut at the whitespace after a sentence end.
fn sentences(paragraph: &str) -> Vec<&str> {
    let mut parts = Vec::new();
    let mut start = 0;
    let mut previous = None;
    let mut chars = paragraph.char_indices().peekable();
    while let Some((at, c)) = chars.next() {
        if is_space(c) && matches!(previous, Some('.' | '!' | '?')) {
            parts.push(&paragraph[start..at]);
            let mut end = at + c.len_utf8();
            while let Some((next, space)) = chars.peek().copied().filter(|(_, c)| is_space(*c)) {
                end = next + space.len_utf8();
                chars.next();
            }
            start = end;
            previous = None;
            continue;
        }
        previous = Some(c);
    }
    parts.push(&paragraph[start..]);
    parts
}

/// A paragraph longer than a chunk splits at line breaks, then sentence ends, then hard.
fn split_long(paragraph: &str, max_chars: usize) -> Vec<String> {
    if len16(paragraph) <= max_chars {
        return vec![paragraph.to_owned()];
    }
    let by_line: Vec<&str> = paragraph.split_inclusive('\n').collect();
    for parts in [by_line, sentences(paragraph)] {
        let parts: Vec<&str> = parts.into_iter().filter(|part| !part.is_empty()).collect();
        if parts.len() < 2 {
            continue;
        }
        let mut out: Vec<String> = Vec::new();
        let mut current = String::new();
        for part in parts {
            if !current.is_empty() && len16(&current) + len16(part) + 1 > max_chars {
                out.push(trim(&current).to_owned());
                current.clear();
            }
            if !current.is_empty() && !current.ends_with('\n') {
                current.push(' ');
            }
            current.push_str(part);
        }
        if !is_blank(&current) {
            out.push(trim(&current).to_owned());
        }
        return out
            .into_iter()
            .flat_map(
                |piece| if len16(&piece) > max_chars { split_long(&piece, max_chars) } else { vec![piece] },
            )
            .collect();
    }
    // Counted in UTF-16 units like `slice`, but never through the middle of a character: a
    // character that would straddle the cut goes to the next piece.
    let mut out = Vec::new();
    let mut current = String::new();
    let mut length = 0;
    for c in paragraph.chars() {
        if length + c.len_utf16() > max_chars && !current.is_empty() {
            out.push(std::mem::take(&mut current));
            length = 0;
        }
        current.push(c);
        length += c.len_utf16();
    }
    if !current.is_empty() {
        out.push(current);
    }
    out
}
