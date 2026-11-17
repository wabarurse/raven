//! One note → its headings, blocks, tags, aliases and references (`proseMask`, `parseNote`,
//! `headingText`). The TypeScript does this with regular expressions over a masked copy of the
//! text; here each expression is a scanner that walks the bytes once, written to give the same
//! matches — including the ones nobody would design (a `^id` on the next line closing a block,
//! a masked `` `é` `` counting as three spaces of heading indent). The golden cases hold every
//! scanner to the original on a few thousand generated notes.
//!
//! Positions are byte offsets into the note. JavaScript's are UTF-16 units; `unit_of_byte`
//! converts when a number has to be compared with the desktop's.

use memchr::{memchr, memchr2, memmem, memrchr};

use super::chars::{
    char_at, char_before, is_line_terminator, is_tag_char, is_word, is_word_byte, space_run, unquote,
};
use super::{Block, Heading, NoteMetadata, Reference};
use crate::text::{decode_uri_component, is_js_space, js_trim};

/// Every byte but a line feed becomes a space: the region stops being prose, the offsets stay.
fn blank(bytes: &mut [u8]) {
    for byte in bytes {
        if *byte != b'\n' {
            *byte = b' ';
        }
    }
}

fn run_of(bytes: &[u8], byte: u8) -> usize {
    bytes.iter().take_while(|&&b| b == byte).count()
}

/// `/^ {0,3}(`{3,}|~{3,})/`: the fence character and how many of them open or close a block.
fn fence_marker(line: &[u8]) -> Option<(u8, usize)> {
    let indent = run_of(&line[..line.len().min(3)], b' ');
    let marker = *line.get(indent)?;
    if marker != b'`' && marker != b'~' {
        return None;
    }
    let length = run_of(&line[indent..], marker);
    (length >= 3).then_some((marker, length))
}

/// `/^( {4}|\t)/` and not `/^\s*[-*+] /`: an indented code line, unless it is a nested list item.
fn is_indented_code(line: &str) -> bool {
    if !line.starts_with("    ") && !line.starts_with('\t') {
        return false;
    }
    let rest = line.trim_start_matches(is_js_space).as_bytes();
    !(matches!(rest.first(), Some(b'-' | b'*' | b'+')) && rest.get(1) == Some(&b' '))
}

fn mask_code_lines(content: &str, mask: &mut [u8]) {
    let source = content.as_bytes();
    let mut fence: Option<(u8, usize)> = None;
    let mut at = 0;
    while at < source.len() {
        let end = memchr(b'\n', &source[at..]).map_or(source.len(), |found| at + found + 1);
        let marker = fence_marker(&source[at..end]);
        let literal = match fence {
            Some((open, length)) => {
                if marker.is_some_and(|(close, count)| close == open && count >= length) {
                    fence = None;
                }
                true
            }
            None if marker.is_some() => {
                fence = marker;
                true
            }
            None => is_indented_code(&content[at..end]),
        };
        if literal {
            blank(&mut mask[at..end]);
        }
        at = end;
    }
}

/// The first place at or after `from` where `count` backticks stand together.
fn backticks_at(mask: &[u8], from: usize, count: usize) -> Option<usize> {
    let mut at = from;
    loop {
        at += memchr(b'`', mask.get(at..)?)?;
        let run = run_of(&mask[at..], b'`');
        if run >= count {
            return Some(at);
        }
        at += run;
    }
}

/// ``/(`+)([^`]|(?!\1)`)*?\1/g``: an opening run closes at the nearest run at least as long;
/// failing that the engine retries with a shorter opening, which is why ``` ``x ``` masks only
/// its first two backticks.
fn mask_inline_code(mask: &mut [u8]) {
    let mut at = 0;
    while let Some(found) = memchr(b'`', &mask[at..]) {
        let start = at + found;
        let run = run_of(&mask[start..], b'`');
        let end = (1..=run).rev().find_map(|count| Some(backticks_at(mask, start + count, count)? + count));
        // No shorter opening closes either: there is no backtick after this run at all.
        let Some(end) = end else { break };
        blank(&mut mask[start..end]);
        at = end;
    }
}

/// `/%%[\s\S]*?(?:%%|$)|<!--[\s\S]*?(?:-->|$)/g`: comments, closed or running to the end.
fn mask_comments(mask: &mut [u8]) {
    let mut at = 0;
    while let Some(found) = memchr2(b'%', b'<', &mask[at..]) {
        let start = at + found;
        let (open, close): (&[u8], &[u8]) =
            if mask[start] == b'%' { (b"%%", b"%%") } else { (b"<!--", b"-->") };
        if !mask[start..].starts_with(open) {
            at = start + 1;
            continue;
        }
        let body = start + open.len();
        let end = memmem::find(&mask[body..], close).map_or(mask.len(), |found| body + found + close.len());
        blank(&mut mask[start..end]);
        at = end;
    }
}

fn masked(content: &str) -> Vec<u8> {
    let mut mask = content.as_bytes().to_vec();
    mask_code_lines(content, &mut mask);
    if memchr(b'`', &mask).is_some() {
        mask_inline_code(&mut mask);
    }
    mask_comments(&mut mask);
    mask
}

fn into_text(mask: Vec<u8>) -> String {
    // Every masked range starts and ends at an ASCII delimiter, a line end or the text's end.
    String::from_utf8(mask).expect("masking replaces whole characters")
}

/// The note with its literal regions — fenced and indented code, inline code, `%%` and HTML
/// comments — blanked to spaces, byte for byte, so every consumer agrees on what is prose.
///
/// One difference from the TypeScript's string, by construction: a masked character becomes as
/// many spaces as it has bytes here, and as many as it has UTF-16 units there.
pub fn prose_mask(content: &str) -> String {
    into_text(masked(content))
}

/// The mask exactly as the TypeScript's string has it: one space per UTF-16 unit blanked. Its
/// offsets are not the note's; it exists for the one consumer that searches the mask for text
/// (attachment URLs), and for the golden comparison.
pub(super) fn js_prose_mask(content: &str) -> String {
    let mask = masked(content);
    if content.is_ascii() {
        return into_text(mask);
    }
    let mut out = Vec::with_capacity(mask.len());
    for (&masked, &original) in mask.iter().zip(content.as_bytes()) {
        if masked == original {
            out.push(masked);
        } else {
            out.extend(std::iter::repeat_n(b' ', masked_width(original)));
        }
    }
    into_text(out)
}

/// `/^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/`: where the front matter's body starts and ends,
/// and where the whole block ends.
fn front_matter(content: &str) -> Option<(usize, usize, usize)> {
    let bytes = content.as_bytes();
    let start = if bytes.starts_with(b"---\n") {
        4
    } else if bytes.starts_with(b"---\r\n") {
        5
    } else {
        return None;
    };
    let mut from = start;
    loop {
        let newline = from + memchr(b'\n', &bytes[from..])?;
        let after = newline + 4;
        if bytes[newline + 1..].starts_with(b"---") {
            let end = if after == bytes.len() {
                Some(after)
            } else if bytes[after] == b'\n' {
                Some(after + 1)
            } else if bytes[after..].starts_with(b"\r\n") {
                Some(after + 2)
            } else {
                None
            };
            if let Some(end) = end {
                let body_end =
                    if newline > start && bytes[newline - 1] == b'\r' { newline - 1 } else { newline };
                return Some((start, body_end, end));
            }
        }
        from = newline + 1;
    }
}

/// `/^\s+-\s+/` taken off the line: the text of a YAML list item.
fn list_item(line: &str) -> Option<&str> {
    let indent = space_run(line);
    let rest = line[indent..].strip_prefix('-')?;
    let gap = space_run(rest);
    (indent > 0 && gap > 0).then(|| &rest[gap..])
}

/// The `tags:` and `aliases:` fields, inline (`[a, b]`) or as a list underneath.
fn read_front_matter(body: &str, metadata: &mut NoteMetadata) {
    #[derive(Clone, Copy)]
    enum Key {
        Tags,
        Aliases,
    }
    fn list(metadata: &mut NoteMetadata, key: Key) -> &mut Vec<String> {
        match key {
            Key::Tags => &mut metadata.tags,
            Key::Aliases => &mut metadata.aliases,
        }
    }
    let mut key: Option<Key> = None;
    for line in body.split('\n') {
        // `/^(tags|aliases):\s*(.*)$/`: `.` stops at a carriage return, so a CRLF line with a
        // value on it is not a field at all — while `tags:\r` is, the `\r` being white space.
        let field = line
            .strip_prefix("tags:")
            .map(|rest| (Key::Tags, rest))
            .or_else(|| line.strip_prefix("aliases:").map(|rest| (Key::Aliases, rest)))
            .map(|(key, rest)| (key, rest.trim_start_matches(is_js_space)))
            .filter(|(_, value)| !value.contains(is_line_terminator));
        if let Some((field, value)) = field {
            key = Some(field);
            let value = value.strip_prefix('[').unwrap_or(value);
            let value = value.strip_suffix(']').unwrap_or(value);
            if !js_trim(value).is_empty() {
                let items = value.split(',').map(unquote).filter(|item| !item.is_empty());
                list(metadata, field).extend(items.map(str::to_owned));
            }
        } else if let Some(field) = key
            && let Some(item) = list_item(line)
        {
            list(metadata, field).push(unquote(item).to_owned());
        } else if !js_trim(line).is_empty() {
            key = None;
        }
    }
}

/// How wide a blanked byte was in the TypeScript's mask: a character there is one or two
/// spaces (its UTF-16 units) however many bytes it has here.
fn masked_width(original: u8) -> usize {
    match original {
        0x80..=0xbf => 0,
        0xf0..=0xff => 2,
        _ => 1,
    }
}

/// Whether a line starts at `at`: the text does, or a line terminator ends just before it.
fn at_line_start(mask: &[u8], at: usize) -> bool {
    at == 0
        || matches!(mask[at - 1], b'\n' | b'\r')
        || (at >= 3 && mask[at - 3] == 0xe2 && mask[at - 2] == 0x80 && matches!(mask[at - 1], 0xa8 | 0xa9))
}

/// `/^ {0,3}(#{1,6})[\t ]+[^\r\n]*/gm` over the mask; the title is read from the note itself.
fn scan_headings(content: &str, mask: &[u8], headings: &mut Vec<Heading>) {
    let source = content.as_bytes();
    let mut at = 0;
    while let Some(found) = memchr(b'#', &mask[at..]) {
        let hash = at + found;
        let count = run_of(&mask[hash..], b'#');
        at = hash + count;
        if count > 6 || !matches!(mask.get(hash + count), Some(b' ' | b'\t')) {
            continue;
        }
        // Up to three spaces of indent, counted the way the TypeScript's mask counts them.
        let mut from = hash;
        let mut indent = 0;
        while from > 0 && mask[from - 1] == b' ' && indent <= 3 {
            from -= 1;
            indent += masked_width(source[from]);
        }
        if indent > 3 || !at_line_start(mask, from) {
            continue;
        }
        let to = memchr2(b'\r', b'\n', &mask[at..]).map_or(mask.len(), |found| at + found);
        at = to;
        let title = heading_text(heading_source(&content[from..to]));
        if !title.is_empty() {
            headings.push(Heading { title, level: count as u8, from, to });
        }
    }
}

/// The heading line without `/^ {0,3}#{1,6}[\t ]+/` and without `/[\t ]+#+[\t ]*$/`.
fn heading_source(line: &str) -> &str {
    const BLANK: [char; 2] = [' ', '\t'];
    let bytes = line.as_bytes();
    let indent = run_of(&bytes[..bytes.len().min(3)], b' ');
    let hashes = run_of(&bytes[indent..], b'#');
    let mut text = line;
    if (1..=6).contains(&hashes) && matches!(bytes.get(indent + hashes), Some(b' ' | b'\t')) {
        text = line[indent + hashes..].trim_start_matches(BLANK);
    }
    let open = text.trim_end_matches(BLANK).trim_end_matches('#');
    let closed = open.trim_end_matches(BLANK);
    let has_closing_hashes = open.len() < text.trim_end_matches(BLANK).len() && closed.len() < open.len();
    if has_closing_hashes { closed } else { text }
}

/// `/^.*\s\^([\w-]+)\s*$/gm`: a block id closes its line. The white space before the caret may
/// be the line break itself, so `text\n^id` is one block; and the greedy `.*` means the last
/// caret that works wins, the one on the next line included.
fn scan_blocks(content: &str, mask: &str, blocks: &mut Vec<Block>) {
    let bytes = mask.as_bytes();
    let mut consumed = 0;
    let mut scan = 0;
    while let Some(found) = memchr(b'^', &bytes[scan..]) {
        let caret = scan + found;
        scan = caret + 1;
        let Some((before, space)) = char_before(mask, caret) else { continue };
        if !is_js_space(before) {
            continue;
        }
        // The line this caret could close: the one its white space is on, or ends.
        let line_start = mask[..space]
            .rfind(is_line_terminator)
            .map_or(0, |at| at + char_at(mask, at).map_or(1, char::len_utf8));
        if line_start < consumed {
            continue;
        }
        let candidates_end = if is_line_terminator(before) {
            caret + 1
        } else {
            match mask[caret..].find(is_line_terminator) {
                Some(at) => caret + at + char_at(mask, caret + at).map_or(1, char::len_utf8) + 1,
                None => bytes.len(),
            }
        }
        .min(bytes.len());
        let mut window = candidates_end;
        let mut block = None;
        while let Some(at) = memrchr(b'^', &bytes[line_start..window]) {
            let candidate = line_start + at;
            window = candidate;
            if let Some((id_end, end)) = block_id(mask, candidate) {
                block = Some((candidate + 1..id_end, end));
                break;
            }
        }
        match block {
            Some((id, end)) => {
                blocks.push(Block {
                    id: mask[id].to_owned(),
                    from: paragraph_start(content, line_start),
                    to: end,
                });
                consumed = end;
                scan = scan.max(end);
            }
            None => scan = scan.max(candidates_end),
        }
    }
}

/// `\s\^([\w-]+)\s*$` at one caret: where the id ends and where the match ends.
fn block_id(mask: &str, caret: usize) -> Option<(usize, usize)> {
    let bytes = mask.as_bytes();
    if !char_before(mask, caret).is_some_and(|(c, _)| is_js_space(c)) {
        return None;
    }
    let id_end = caret + 1 + bytes[caret + 1..].iter().take_while(|&&b| is_word_byte(b) || b == b'-').count();
    if id_end == caret + 1 {
        return None;
    }
    // `\s*$`: all the white space if it runs to the end, else up to its last line break.
    let space = space_run(&mask[id_end..]);
    if id_end + space == bytes.len() {
        return Some((id_end, bytes.len()));
    }
    let last_break = mask[id_end..id_end + space].rfind(is_line_terminator)?;
    Some((id_end, id_end + last_break))
}

/// A block reaches back over the lines directly above it, to the start of its paragraph.
fn paragraph_start(content: &str, line_start: usize) -> usize {
    let bytes = content.as_bytes();
    let mut from = line_start;
    while from > 1 && bytes[from - 1] == b'\n' && bytes[from - 2] != b'\n' {
        from = memrchr(b'\n', &bytes[..from - 1]).map_or(0, |at| at + 1);
    }
    from
}

/// `/(^|\s)#([\p{L}\p{N}_/-]+)/gu`.
fn scan_tags(mask: &str, tags: &mut Vec<String>) {
    let bytes = mask.as_bytes();
    let mut at = 0;
    while let Some(found) = memchr(b'#', &bytes[at..]) {
        let hash = at + found;
        at = hash + 1;
        let after_space = match hash.checked_sub(1).map(|before| bytes[before]) {
            None => true,
            Some(byte) if byte.is_ascii() => is_js_space(char::from(byte)),
            Some(_) => char_before(mask, hash).is_some_and(|(c, _)| is_js_space(c)),
        };
        if !after_space {
            continue;
        }
        let length: usize = mask[at..].chars().take_while(|&c| is_tag_char(c)).map(char::len_utf8).sum();
        if length > 0 {
            tags.push(mask[at..at + length].to_owned());
            at += length;
        }
    }
}

/// An odd number of backslashes before `at` escapes what starts there.
fn is_escaped(content: &str, at: usize) -> bool {
    content.as_bytes()[..at].iter().rev().take_while(|&&b| b == b'\\').count() % 2 == 1
}

/// `/!?\[\[([^\]\n]+)\]\]/g`: `[[target]]`, `[[target|alias]]`, and `![[…]]` for an embed.
fn scan_wiki_links(content: &str, mask: &str, references: &mut Vec<Reference>) {
    let bytes = mask.as_bytes();
    let mut at = 0;
    while let Some(found) = memmem::find(&bytes[at..], b"[[") {
        let open = at + found;
        let body = open + 2;
        let Some(stop) = memchr2(b']', b'\n', &bytes[body..]).map(|found| body + found) else { break };
        // Whatever stopped the body, no `[[` before it can do better.
        at = stop + 1;
        if stop == body || bytes[stop] != b']' || bytes.get(stop + 1) != Some(&b']') {
            continue;
        }
        at = stop + 2;
        let embed = open > 0 && bytes[open - 1] == b'!';
        let from = open - usize::from(embed);
        if is_escaped(content, from) {
            continue;
        }
        let (target, alias) = match mask[body..stop].split_once('|') {
            Some((target, alias)) => (target, Some(alias.to_owned())),
            None => (&mask[body..stop], None),
        };
        references.push(Reference { from, to: at, target: target.to_owned(), alias, embed });
    }
}

/// `/^[a-z][a-z\d+.-]*:/i`: the link leaves the vault.
fn has_scheme(href: &str) -> bool {
    let bytes = href.as_bytes();
    bytes.first().is_some_and(u8::is_ascii_alphabetic)
        && bytes[1..]
            .iter()
            .find(|&&b| !(b.is_ascii_alphanumeric() || matches!(b, b'+' | b'.' | b'-')))
            .is_some_and(|&b| b == b':')
}

/// `/\.md(?:#|$)/i`: where a `.md` that ends the path sits.
fn md_suffix(target: &str) -> Option<usize> {
    let bytes = target.as_bytes();
    (0..bytes.len().saturating_sub(2)).find(|&at| {
        bytes[at] == b'.'
            && bytes[at + 1..at + 3].eq_ignore_ascii_case(b"md")
            && matches!(bytes.get(at + 3), None | Some(b'#'))
    })
}

/// `/(!?)\[([^\]\n]+)\]\(([^\s)]+)\)/g`, kept when it points at a note: `[text](Note.md#part)`
/// or `[text](#part)`.
fn scan_markdown_links(content: &str, mask: &str, references: &mut Vec<Reference>) {
    let bytes = mask.as_bytes();
    let wiki = references.len();
    let mut at = 0;
    while let Some(found) = memchr(b'[', &bytes[at..]) {
        let open = at + found;
        let label = open + 1;
        let Some(close) = memchr2(b']', b'\n', &bytes[label..]).map(|found| label + found) else { break };
        // A later `[` before `close` would read the same label end and fail the same way.
        at = close + 1;
        if close == label || bytes[close] != b']' || bytes.get(close + 1) != Some(&b'(') {
            continue;
        }
        let href = close + 2;
        let length: usize =
            mask[href..].chars().take_while(|&c| c != ')' && !is_js_space(c)).map(char::len_utf8).sum();
        let end = href + length;
        if length == 0 || bytes.get(end) != Some(&b')') {
            continue;
        }
        at = end + 1;
        let embed = open > 0 && bytes[open - 1] == b'!';
        let from = open - usize::from(embed);
        let href = &mask[href..end];
        if is_escaped(content, from) || has_scheme(href) || href.starts_with("//") {
            continue;
        }
        // A link inside a wiki link belongs to the wiki link.
        let wiki_links = &references[..wiki];
        let before = wiki_links.partition_point(|reference| reference.from <= from);
        if before > 0 && from < wiki_links[before - 1].to {
            continue;
        }
        // Malformed escapes are kept as written.
        let mut target = decode_uri_component(href).unwrap_or_else(|| href.to_owned());
        let suffix = md_suffix(&target);
        if !target.starts_with('#') && suffix.is_none() {
            continue;
        }
        if let Some(suffix) = suffix {
            target.replace_range(suffix..suffix + 3, "");
        }
        references.push(Reference {
            from,
            to: at,
            target,
            alias: Some(mask[label..close].to_owned()),
            embed,
        });
    }
}

/// `[...new Set(items)]`: first occurrences, in order.
fn dedupe(items: &mut Vec<String>) {
    if items.len() < 2 {
        return;
    }
    if items.len() <= 16 {
        let mut kept = 0;
        for at in 0..items.len() {
            if !items[..kept].contains(&items[at]) {
                items.swap(kept, at);
                kept += 1;
            }
        }
        items.truncate(kept);
    } else {
        let mut seen = std::collections::HashSet::with_capacity(items.len());
        items.retain(|item| seen.insert(item.clone()));
    }
}

/// `parseNote`: what the index knows about one note.
pub fn parse_note(content: &str) -> NoteMetadata {
    let mut metadata = NoteMetadata::default();
    let mut mask = masked(content);
    if let Some((start, body_end, end)) = front_matter(content) {
        read_front_matter(&content[start..body_end], &mut metadata);
        blank(&mut mask[..end]);
    }
    let mask = into_text(mask);
    let bytes = mask.as_bytes();
    let hash = memchr(b'#', bytes).is_some();
    if hash {
        scan_headings(content, bytes, &mut metadata.headings);
    }
    if memchr(b'^', bytes).is_some() {
        scan_blocks(content, &mask, &mut metadata.blocks);
    }
    if hash {
        scan_tags(&mask, &mut metadata.tags);
    }
    if memchr(b'[', bytes).is_some() {
        scan_wiki_links(content, &mask, &mut metadata.references);
        scan_markdown_links(content, &mask, &mut metadata.references);
        metadata.references.sort_by_key(|reference| reference.from);
    }
    for tag in &mut metadata.tags {
        if tag.starts_with('#') {
            tag.remove(0);
        }
    }
    dedupe(&mut metadata.tags);
    dedupe(&mut metadata.aliases);
    metadata
}

/// What a heading reads as, which is what `[[Note#Heading]]` is matched against: inline code
/// keeps its words, links their labels, emphasis and escapes lose their marks.
pub fn heading_text(text: &str) -> String {
    if !text.bytes().any(|b| matches!(b, b'`' | b'[' | b'*' | b'_' | b'~' | b'=' | b'\\')) {
        return js_trim(text).to_owned();
    }
    let text = unwrap_inline_code(text);
    let text = unwrap_wiki_links(&text, false);
    let text = unwrap_markdown_links(&text, false);
    let text = unwrap_double_marks(&text);
    let text = unwrap_emphasis(&text);
    let text = unescape(&text);
    js_trim(&text).to_owned()
}

/// ``/`+([^`]+)`+/g`` → `$1`.
fn unwrap_inline_code(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    let mut at = 0;
    while let Some(found) = memchr(b'`', &bytes[at..]) {
        let open = at + found;
        let body = open + run_of(&bytes[open..], b'`');
        let Some(close) = memchr(b'`', &bytes[body..]).map(|found| body + found) else { break };
        out.push_str(&text[copied..open]);
        out.push_str(&text[body..close]);
        copied = close + run_of(&bytes[close..], b'`');
        at = copied;
    }
    out.push_str(&text[copied..]);
    out
}

/// One `[[target]]` or `[[target|alias]]`, and where it ends.
pub(super) struct WikiLink<'a> {
    pub target: &'a str,
    pub alias: Option<&'a str>,
    pub end: usize,
}

/// `\[\[([^|\]]+)(?:\|([^\]]+))?\]\]` with its `[[` at `open`: the target runs to the first `|`
/// or `]`, the alias to the first `]`, neither may be empty, and `]]` must follow.
pub(super) fn wiki_link_at(text: &str, open: usize) -> Option<WikiLink<'_>> {
    let bytes = text.as_bytes();
    let target = open + 2;
    let stop = target + bytes[target..].iter().position(|&b| b == b'|' || b == b']')?;
    if stop == target {
        return None;
    }
    if bytes[stop] == b']' {
        return (bytes.get(stop + 1) == Some(&b']')).then(|| WikiLink {
            target: &text[target..stop],
            alias: None,
            end: stop + 2,
        });
    }
    let alias = stop + 1;
    let close = alias + memchr(b']', &bytes[alias..])?;
    (close > alias && bytes.get(close + 1) == Some(&b']')).then(|| WikiLink {
        target: &text[target..stop],
        alias: Some(&text[alias..close]),
        end: close + 2,
    })
}

/// `/\[\[([^|\]]+)(?:\|([^\]]+))?\]\]/g` → the alias, or the target. With `bang`, a leading
/// `!` goes too (`stripMarkdown`'s form of the same expression).
pub(super) fn unwrap_wiki_links(text: &str, bang: bool) -> String {
    let bytes = text.as_bytes();
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    let mut at = 0;
    while let Some(found) = memmem::find(&bytes[at..], b"[[") {
        let open = at + found;
        match wiki_link_at(text, open) {
            Some(link) => {
                let start = open - usize::from(bang && open > copied && bytes[open - 1] == b'!');
                out.push_str(&text[copied..start]);
                out.push_str(link.alias.unwrap_or(link.target));
                copied = link.end;
                at = link.end;
            }
            None => at = open + 1,
        }
    }
    out.push_str(&text[copied..]);
    out
}

/// `/!?\[([^\]]*)\]\([^)]+\)/g` → `$1`; with `empty_href`, `[^)]*` instead (`stripMarkdown`).
pub(super) fn unwrap_markdown_links(text: &str, empty_href: bool) -> String {
    let bytes = text.as_bytes();
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    let mut at = 0;
    while let Some(found) = memchr(b'[', &bytes[at..]) {
        let open = at + found;
        let label = open + 1;
        let Some(close) = memchr(b']', &bytes[label..]).map(|found| label + found) else { break };
        at = open + 1;
        if bytes.get(close + 1) != Some(&b'(') {
            continue;
        }
        let href = close + 2;
        let Some(end) = memchr(b')', &bytes[href..]).map(|found| href + found) else { continue };
        if end == href && !empty_href {
            continue;
        }
        let start = open - usize::from(open > copied && bytes[open - 1] == b'!');
        out.push_str(&text[copied..start]);
        out.push_str(&text[label..close]);
        copied = end + 1;
        at = copied;
    }
    out.push_str(&text[copied..]);
    out
}

/// `/(\*\*|__|~~|==)(.*?)\1/g` → `$2`: the pair closes at its nearest twin on the same line.
fn unwrap_double_marks(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    let mut at = 0;
    while at + 1 < bytes.len() {
        let mark = bytes[at];
        if !matches!(mark, b'*' | b'_' | b'~' | b'=') || bytes[at + 1] != mark {
            at += 1;
            continue;
        }
        let body = at + 2;
        let line_end = text[body..].find(is_line_terminator).map_or(bytes.len(), |found| body + found);
        match memmem::find(&bytes[body..line_end], &[mark, mark]) {
            Some(found) => {
                out.push_str(&text[copied..at]);
                out.push_str(&text[body..body + found]);
                copied = body + found + 2;
                at = copied;
            }
            None => at += 1,
        }
    }
    out.push_str(&text[copied..]);
    out
}

/// `[*_](?=\S)(.+?)\2(?=\W|$)` with the mark at `mark`: where the closing mark is.
fn emphasis_close(text: &str, mark: usize) -> Option<usize> {
    let bytes = text.as_bytes();
    let symbol = *bytes.get(mark)?;
    if symbol != b'*' && symbol != b'_' {
        return None;
    }
    let first = char_at(text, mark + 1)?;
    if is_js_space(first) {
        return None;
    }
    let mut at = mark + 1 + first.len_utf8();
    for c in text[at..].chars() {
        if bytes[at] == symbol && char_at(text, at + 1).is_none_or(|next| !is_word(next)) {
            return Some(at);
        }
        if is_line_terminator(c) {
            return None;
        }
        at += c.len_utf8();
    }
    None
}

/// `/(^|\W)([*_])(?=\S)(.+?)\2(?=\W|$)/g` → `$1$3`.
fn unwrap_emphasis(text: &str) -> String {
    if !text.bytes().any(|b| b == b'*' || b == b'_') {
        return text.to_owned();
    }
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    let mut at = 0;
    while let Some(c) = char_at(text, at) {
        // At the very start the mark may come first; anywhere, after one non-word character.
        let mut found = (at == 0).then(|| emphasis_close(text, 0).map(|close| (0, close))).flatten();
        if found.is_none() && !is_word(c) {
            let mark = at + c.len_utf8();
            found = emphasis_close(text, mark).map(|close| (mark, close));
        }
        match found {
            Some((mark, close)) => {
                out.push_str(&text[copied..mark]);
                out.push_str(&text[mark + 1..close]);
                copied = close + 1;
                at = copied;
            }
            None => at += c.len_utf8(),
        }
    }
    out.push_str(&text[copied..]);
    out
}

/// ``/\\([\\`*{}[\]()#+.!_>-])/g`` → `$1`.
fn unescape(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    let mut at = 0;
    while let Some(found) = memchr(b'\\', &bytes[at..]) {
        let slash = at + found;
        if bytes.get(slash + 1).is_some_and(|b| b"\\`*{}[]()#+.!_>-".contains(b)) {
            out.push_str(&text[copied..slash]);
            copied = slash + 1;
            at = slash + 2;
        } else {
            at = slash + 1;
        }
    }
    out.push_str(&text[copied..]);
    out
}
