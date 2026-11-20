//! What is done to the model's answer before it reaches the note: `cleanModelOutput`,
//! `polishMarkdown`, `forceLowercase`, and the two small tests the screens use.

use regex::Captures;

use super::js::{fancy_re, is_blank, is_line_end, len16, re, trim, trim_end};
use super::segment::fence_open;

re!(PREAMBLE, r"^(?i-u:here(?:'s| is)|sure|certainly|okay|ok)(?-u:\b)[^\n]*:\s*\n+");
fancy_re!(
    WRAPPING_FENCE,
    r"^(`{3,}|~{3,})\s*(?:[Mm][Aa][Rr][Kk][Dd][Oo][Ww][Nn]|[Mm][Dd])?\s*\n((?:[^\n]|\n)*?)\n\1\s*$"
);
re!(TITLE_HEADING, r"^#\s+(.+)\n+");
re!(NOT_WORD, r"[^\p{L}\p{N}]+");

fn normalise(text: &str) -> String {
    NOT_WORD.replace_all(&text.to_lowercase(), "").into_owned()
}

/// Strips what small models wrap their answer in: a "Here is…" line, a ```markdown fence, a
/// title we asked them not to add.
pub fn clean_model_output(output: &str, title: &str) -> String {
    let mut text = trim(output).to_owned();
    if let Some(found) = PREAMBLE.find(&text) {
        text.drain(..found.end());
    }
    if let Ok(Some(fenced)) = WRAPPING_FENCE.captures(&text) {
        text = fenced.get(2).map_or("", |inner| inner.as_str()).to_owned();
    }
    if let Some(heading) = TITLE_HEADING.captures(&text)
        && !title.is_empty()
        && normalise(&heading[1]) == normalise(title)
    {
        let end = heading.get(0).map_or(0, |all| all.end());
        text.drain(..end);
    }
    trim(&text).to_owned()
}

re!(ANY_FENCE, r"^\s*(`{3,}|~{3,})");
re!(EMPTY_HEADING, r"^#{1,6}\s*$");
re!(EMPTY_ITEM, r"^\s*([-*+]|\d+[.)])(\s+\[[ x]\])?\s*$");
re!(SEPARATOR, r"^\s*(-{3,}|\*{3,}|_{3,})\s*$");
re!(HEADING_GAP, r"^(#{1,6})\s{2,}");
re!(HEADING, r"^#{1,6} ");
re!(HEADING_COLON, r"\s*:$");
re!(HEADING_MARK, r"^#{1,6}\s+");
// `[^:]{0,40}` counts UTF-16 units in the original; the length is checked in `is_label`.
re!(LABEL, r"^[^\s#>*\-|`][^:]*:$");
re!(LIST_START, r"^\s*([-*+] |\d+\. )");
re!(BOLD_LINE, r"^\*\*([^*]+?)\*\*:?$");
re!(BOLD_COLON_LINE, r"^\*\*([^*]+?):\*\*$");
re!(STAR_BULLET, r"^(\s*)[*+] ");
re!(WIKI_LINK, r"(!?)\[\[([^\]\n]+)\]\]");
re!(MARKDOWN_LINK, r"\[([^\]\n]+)\]\((https?://[^)\s]+)\)");
re!(LEADING_SEPARATORS, r"^(\s*---\s*\n)+");

/// `/^# /m`.
fn has_h1(source: &str) -> bool {
    source.split(is_line_end).any(|line| line.starts_with("# "))
}

/// `/^[^\s#>*\-|`][^:]{0,40}:$/`: a first character, at most forty more, the colon.
fn is_label(line: &str) -> bool {
    len16(line) <= 42 && LABEL.is_match(line)
}

fn last_filled(lines: &[String]) -> Option<&str> {
    lines.iter().rev().map(String::as_str).find(|line| !is_blank(line))
}

/// Makes the model's markdown consistent: a line that is only bold text is a heading it did
/// not mark as one, so is a short "Label:" line right above a list, a `---` separator goes
/// between main (`## `) sections (none inside a selection), `*`/`+` bullets become `-`, a `# `
/// title (the note already has one) steps down to `## `, empty headings go, and a
/// [[wiki link]] the author never wrote is unwrapped to plain text.
pub fn polish_markdown(markdown: &str, source: &str, selection: bool) -> String {
    let source_has_h1 = has_h1(source);
    let mut seen_h2 = false;
    let mut lines: Vec<String> = Vec::new();
    let mut fence = false;
    let all: Vec<&str> = markdown.split('\n').collect();
    let next_line = |at: usize| all[at + 1..].iter().copied().find(|line| !is_blank(line)).unwrap_or("");
    for (at, raw) in all.iter().enumerate() {
        let mut line = trim_end(raw).to_owned();
        if ANY_FENCE.is_match(&line) {
            fence = !fence;
        }
        if !fence {
            if EMPTY_HEADING.is_match(&line) {
                continue;
            }
            // An empty list item ("- " with nothing after it) is leftover scaffolding.
            if EMPTY_ITEM.is_match(&line) {
                continue;
            }
            // Separators are ours to place (below): the model scatters them, stacks them, and a
            // "---" right under a line of text would turn that line into a heading.
            if SEPARATOR.is_match(&line) {
                continue;
            }
            line = HEADING_GAP.replace(&line, "$1 ").into_owned();
            if HEADING.is_match(&line) {
                line = HEADING_COLON.replace(&line, "").into_owned();
            }
            // A heading inside a highlighted piece would cut the note in half: keep the words,
            // drop the rank.
            if selection && HEADING.is_match(&line) {
                line = format!("**{}**", HEADING_MARK.replace(&line, ""));
            }
            if !source_has_h1 && line.starts_with("# ") {
                line.insert(0, '#');
            }
            // A bold-only or "Label:" line is a heading the model did not mark as one — but not
            // inside a selection, which gets no headings at all.
            let label = !selection && is_label(&line) && LIST_START.is_match(next_line(at));
            let bold: Option<String> = if selection {
                None
            } else if let Some(found) = BOLD_LINE.captures(&line).or_else(|| BOLD_COLON_LINE.captures(&line))
            {
                Some(found[1].to_owned())
            } else if label {
                // `label.slice(0, -1)`: without the colon it ends with.
                Some(line[..line.len() - 1].to_owned())
            } else {
                None
            };
            if let Some(bold) = bold {
                let words = trim(bold.strip_suffix(':').unwrap_or(&bold));
                line = format!("{}{words}", if seen_h2 { "### " } else { "## " });
            }
            if line.starts_with("## ") {
                // A separator between main sections (blank lines around it, or "---" under text
                // is a setext heading).
                if seen_h2 && last_filled(&lines) != Some("---") {
                    lines.extend([String::new(), "---".to_owned(), String::new()]);
                }
                seen_h2 = true;
            }
            // `* ` and `+ ` bullets become `- `, a task box behind them included.
            line = STAR_BULLET.replace(&line, "$1- ").into_owned();
            line = WIKI_LINK
                .replace_all(&line, |link: &Captures<'_>| {
                    if source.contains(&link[0]) || !link[1].is_empty() {
                        link[0].to_owned()
                    } else {
                        link[2].to_owned()
                    }
                })
                .into_owned();
            // A [text](url) the author never wrote is the model's invention: keep the words,
            // drop the link.
            line = MARKDOWN_LINK
                .replace_all(&line, |link: &Captures<'_>| {
                    if source.contains(&link[2]) { link[0].to_owned() } else { link[1].to_owned() }
                })
                .into_owned();
        }
        lines.push(line);
    }
    let joined = tighten_blank_lines(&drop_empty_headings(lines)).join("\n");
    trim(&LEADING_SEPARATORS.replace(&joined, "")).to_owned()
}

re!(BLOCK_LINE, r"^\s*(#{1,6} |[-*+] |\d+[.)] |>|\||---\s*$|`{3,}|~{3,})");
re!(HEADING_OR_SEPARATOR, r"^\s*(#{1,6} |---\s*$)");
re!(SEPARATOR_OR_TABLE, r"^\s*(---\s*$|\|)");

/// A plain paragraph line: not a heading, list item, quote, table row, separator or code fence.
fn is_paragraph_line(line: &str) -> bool {
    !is_blank(line) && !BLOCK_LINE.is_match(line)
}

/// The editor's live view shows every blank line as an empty line, and the model puts one
/// after every heading, between list items and around every separator. Keep a blank line only
/// where Markdown needs one: before a paragraph that follows a paragraph, list, quote or table
/// (it would join them), and before a separator or table that follows a paragraph (a "---"
/// right under a paragraph would make that paragraph a heading).
fn tighten_blank_lines(lines: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let mut fence = false;
    for (at, line) in lines.iter().enumerate() {
        if ANY_FENCE.is_match(line) {
            fence = !fence;
        }
        if fence || !is_blank(line) {
            out.push(line.clone());
            continue;
        }
        let next = lines[at + 1..].iter().find(|line| !is_blank(line));
        let (Some(previous), Some(next)) = (last_filled(&out), next) else { continue };
        if out.last().is_some_and(|last| is_blank(last)) {
            continue;
        }
        // A paragraph after anything but a heading or separator would otherwise be swallowed
        // by it (a list item's or quote's lazy continuation, a table row, the previous
        // paragraph).
        let opens_block = !HEADING_OR_SEPARATOR.is_match(previous);
        if (is_paragraph_line(next) && opens_block)
            || (is_paragraph_line(previous) && SEPARATOR_OR_TABLE.is_match(next))
        {
            out.push(String::new());
        }
    }
    out
}

/// `line.match(/^(#{1,6}) /)?.[1].length`.
fn heading_level(line: &str) -> Option<usize> {
    let level = line.bytes().take_while(|byte| *byte == b'#').count();
    ((1..=6).contains(&level) && line.as_bytes().get(level) == Some(&b' ')).then_some(level)
}

/// A heading with nothing under it — only a same-or-higher heading, a separator or the end
/// follows — goes, with its separator.
fn drop_empty_headings(lines: Vec<String>) -> Vec<String> {
    let mut out = lines;
    for at in (0..out.len()).rev() {
        let Some(own) = heading_level(&out[at]) else { continue };
        let next = out[at + 1..].iter().find(|line| !is_blank(line) && *line != "---");
        let empty = match next {
            None => true,
            Some(next) => heading_level(next).is_some_and(|level| level <= own),
        };
        if empty {
            out.remove(at);
        }
    }
    // A separator only between two sections: none at the start, the end, or twice in a row.
    let mut kept: Vec<String> = Vec::new();
    for line in out {
        if line == "---" && last_filled(&kept).is_none_or(|last| last == "---") {
            continue;
        }
        kept.push(line);
    }
    while kept.last().is_some_and(|last| is_blank(last) || last == "---") {
        kept.pop();
    }
    kept
}

re!(WORD, r"[\p{L}][\p{L}\p{N}']*");
re!(UPPERCASE_LETTER, r"\p{Lu}");
fancy_re!(
    KEEP,
    r"(`[^`\n]*`|\[\[[^\]\n]*\]\]|https?://[^\s)>\]]+|(?<![\p{L}\p{N}])#[\p{L}\p{N}_-]+)|\[([^\]\n]*)\]\(([^)\n]*)\)"
);

fn is_acronym(word: &str) -> bool {
    len16(word) > 1 && word == word.to_uppercase() && UPPERCASE_LETTER.is_match(word)
}

fn lowercase_words(text: &str) -> String {
    WORD.replace_all(
        text,
        |word: &Captures<'_>| {
            if is_acronym(&word[0]) { word[0].to_owned() } else { word[0].to_lowercase() }
        },
    )
    .into_owned()
}

fn lowercase_line(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut at = 0;
    for found in KEEP.captures_iter(text).map_while(Result::ok) {
        let Some(all) = found.get(0) else { continue };
        out.push_str(&lowercase_words(&text[at..all.start()]));
        match found.get(1) {
            // What stays as written: code spans, URLs, wiki links, tags.
            Some(kept) => out.push_str(kept.as_str()),
            // A [text](url) link lowercases only its text.
            None => {
                let part = |group: usize| found.get(group).map_or("", |part| part.as_str());
                out.push_str(&format!("[{}]({})", lowercase_words(part(2)), part(3)));
            }
        }
        at = all.end();
    }
    out.push_str(&lowercase_words(&text[at..]));
    out
}

/// No capitals, whatever the model did: every word goes to lowercase except all-caps acronyms
/// (PDF, SQL, SOC2), fenced and inline code, URLs, [[wiki links]] (they name notes) and #tags.
/// A link's text is lowercased, its URL is not. Running it over an already-refined note gives
/// the same result, so refining twice never brings capitals back.
pub fn force_lowercase(markdown: &str) -> String {
    let mut fence: Option<(char, usize)> = None;
    let lines: Vec<String> = markdown
        .split('\n')
        .map(|text| {
            let open = fence_open(text);
            if let Some((mark, run)) = fence {
                if open.is_some_and(|(open_mark, open_run)| open_mark == mark && open_run >= run) {
                    fence = None;
                }
                return text.to_owned();
            }
            if open.is_some() {
                fence = open;
                return text.to_owned();
            }
            lowercase_line(text)
        })
        .collect();
    lines.join("\n")
}

re!(STARTS_BLOCK, r"^\s*(#{1,6} |[-*+] |\d+[.)] |>|\||---)");
re!(STRUCTURE, r"^(#{2,6} |\s*[-*+] |\s*\d+\. |\|)");

/// Block markdown (a list, heading, quote, table) has to start its own line, or it reads as
/// part of the line before.
pub fn starts_block(markdown: &str) -> bool {
    STARTS_BLOCK.is_match(markdown)
}

/// Headings, lists or a table — something that makes the note scannable. (`/…/m`: tried at the
/// start of every line; the `\s*` of a list item may run over the blank lines before it.)
pub fn has_structure(markdown: &str) -> bool {
    let mut starts = vec![0];
    starts.extend(markdown.char_indices().filter(|(_, c)| is_line_end(*c)).map(|(at, c)| at + c.len_utf8()));
    starts.into_iter().any(|start| STRUCTURE.is_match(&markdown[start..]))
}
