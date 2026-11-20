//! `stripMarkdown` and `noteExcerpt`: the line a search result shows. Deliberately lossy, and
//! lossy in exactly the original's way — each regular expression of the TypeScript is one pass
//! here, in the same order, because what one pass leaves decides what the next one finds.

use memchr::{memchr, memmem};

use super::chars::{char_at, char_before, is_line_terminator, last_index_of, slice_units, space_run};
use super::parse::{unwrap_markdown_links, unwrap_wiki_links, wiki_link_at};
use crate::text::{collapse_js_space, is_js_space, js_trim, utf16_len};

/// ```/```[\s\S]*?(?:```|$)/g``` → a space: a code block, closed or running to the end.
fn drop_fences(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    while let Some(found) = memmem::find(&bytes[copied..], b"```") {
        let open = copied + found;
        let end = memmem::find(&bytes[open + 3..], b"```").map_or(bytes.len(), |found| open + 3 + found + 3);
        out.push_str(&text[copied..open]);
        out.push(' ');
        copied = end;
    }
    out.push_str(&text[copied..]);
    out
}

/// `/[a-z]+:[^\]|]+/i` over a whole link target: `note:…`, `file:…` — an id, not words.
fn is_typed(target: &str) -> bool {
    let letters = target.bytes().take_while(u8::is_ascii_alphabetic).count();
    letters > 0 && target.as_bytes().get(letters) == Some(&b':') && target.len() > letters + 1
}

/// `/!?\[\[[a-z]+:[^\]|]+(?:\|([^\]]+))?\]\]/gi` → the alias, or a space.
fn drop_typed_links(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    let mut at = 0;
    while let Some(found) = memmem::find(&bytes[at..], b"[[") {
        let open = at + found;
        match wiki_link_at(text, open).filter(|link| is_typed(link.target)) {
            Some(link) => {
                let start = open - usize::from(open > copied && bytes[open - 1] == b'!');
                out.push_str(&text[copied..start]);
                out.push_str(link.alias.unwrap_or(" "));
                copied = link.end;
                at = link.end;
            }
            None => at = open + 1,
        }
    }
    out.push_str(&text[copied..]);
    out
}

/// `/<[^>\s][^>]*>/g` → a space: anything shaped like an HTML tag.
fn drop_tags(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    let mut at = 0;
    while let Some(found) = memchr(b'<', &bytes[at..]) {
        let open = at + found;
        at = open + 1;
        let Some(first) = char_at(text, open + 1) else { break };
        if first == '>' || is_js_space(first) {
            continue;
        }
        // No `>` after this `<` means none after any later one.
        let Some(close) = memchr(b'>', &bytes[open + 1..]).map(|found| open + 1 + found) else { break };
        out.push_str(&text[copied..open]);
        out.push(' ');
        copied = close + 1;
        at = copied;
    }
    out.push_str(&text[copied..]);
    out
}

/// Deletes what `prefix` measures at the start of a line — `/^…/gm` → nothing. A line starts at
/// the text's start and after every line terminator; the expressions' leading `\s` may itself
/// swallow line breaks, so the earliest line start that matches wins, and the search resumes
/// where the match ended.
fn delete_at_line_starts(text: &str, prefix: fn(&str) -> Option<usize>) -> String {
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    let mut at = 0;
    loop {
        let starts_line = char_before(text, at).is_none_or(|(c, _)| is_line_terminator(c));
        if starts_line && let Some(length) = prefix(&text[at..]) {
            out.push_str(&text[copied..at]);
            copied = at + length;
            at = copied;
            continue;
        }
        let Some(found) = text[at..].find(is_line_terminator) else { break };
        at += found;
        at += char_at(text, at).map_or(1, char::len_utf8);
    }
    out.push_str(&text[copied..]);
    out
}

/// At most `limit` white-space characters, and only if nothing but `then` follows them: what a
/// greedy `\s{0,limit}` before a fixed character comes to.
fn indent_before(text: &str, limit: usize, then: u8) -> Option<usize> {
    let indent = space_run(text);
    (text.as_bytes().get(indent) == Some(&then) && text[..indent].chars().count() <= limit).then_some(indent)
}

/// `/^\s{0,3}#{1,6}\s+/`.
fn heading_prefix(text: &str) -> Option<usize> {
    let indent = indent_before(text, 3, b'#')?;
    let hashes = text.as_bytes()[indent..].iter().take_while(|&&b| b == b'#').count();
    let gap = space_run(&text[indent + hashes..]);
    (hashes <= 6 && gap > 0).then_some(indent + hashes + gap)
}

/// `/^\s{0,3}>\s?/`.
fn quote_prefix(text: &str) -> Option<usize> {
    let mark = indent_before(text, 3, b'>')? + 1;
    let space = char_at(text, mark).filter(|&c| is_js_space(c)).map_or(0, char::len_utf8);
    Some(mark + space)
}

/// `/^\s*[-*+]\s+(?:\[[ xX]\]\s+)?/`: a list marker, and a task box if one follows.
fn list_prefix(text: &str) -> Option<usize> {
    let bytes = text.as_bytes();
    let indent = space_run(text);
    if !matches!(bytes.get(indent), Some(b'-' | b'*' | b'+')) {
        return None;
    }
    let gap = space_run(&text[indent + 1..]);
    if gap == 0 {
        return None;
    }
    let end = indent + 1 + gap;
    let boxed = bytes.get(end) == Some(&b'[')
        && matches!(bytes.get(end + 1), Some(b' ' | b'x' | b'X'))
        && bytes.get(end + 2) == Some(&b']');
    let after = if boxed { space_run(&text[end + 3..]) } else { 0 };
    Some(if after > 0 { end + 3 + after } else { end })
}

/// Markdown → the words a human reads. Previews only.
pub fn strip_markdown(markdown: &str) -> String {
    let text = drop_fences(markdown);
    let text = drop_typed_links(&text);
    let text = unwrap_wiki_links(&text, true);
    let text = unwrap_markdown_links(&text, true);
    let text = drop_tags(&text);
    let text = delete_at_line_starts(&text, heading_prefix);
    let text = delete_at_line_starts(&text, quote_prefix);
    let mut text = delete_at_line_starts(&text, list_prefix);
    text.retain(|c| !matches!(c, '*' | '_' | '~' | '`'));
    js_trim(&collapse_js_space(&text)).to_owned()
}

/// Nearest space at or before `at`, so a snippet never starts mid-word.
fn word_boundary(content: &str, at: usize) -> usize {
    match last_index_of(content, b' ', at) {
        Some(space) if space + 20 > at => space + 1,
        _ => at,
    }
}

/// A readable one-liner around `offset`: markdown syntax and link ids stripped, the window
/// centred on the match and cut on a word boundary. `offset` and `length` are in JavaScript's
/// units (the desktop shows 150), so the cut falls where the desktop's does.
pub fn note_excerpt(content: &str, offset: usize, length: usize) -> String {
    let line_start = last_index_of(content, b'\n', offset.saturating_sub(1)).map_or(0, |at| at + 1);
    // Start at the line, unless the match is far into it — then a little before it.
    let from = if offset > line_start + 60 { word_boundary(content, offset - 40) } else { line_start };
    let text = strip_markdown(&slice_units(content, from, from + length * 3));
    let lead = if from > line_start { "…" } else { "" };
    if utf16_len(&text) <= length {
        return format!("{lead}{text}");
    }
    let cut = last_index_of(&text, b' ', length).filter(|&cut| cut as f64 > length as f64 * 0.6);
    let kept = slice_units(&text, 0, cut.unwrap_or(length));
    format!("{lead}{}…", kept.trim_end_matches(is_js_space))
}
