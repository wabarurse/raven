//! `shared/ui/src/lib/exportNotePdf.ts`: a note's markdown as the print-ready HTML document the
//! desktop hands to its hidden WebKit view (inventory row P2). `markdown_to_html`,
//! `build_note_html` and `sanitize_file_name` are ports held byte for byte to the TypeScript by
//! `golden/exportHtml.ts`; the patterns are the originals, read the JavaScript way (`\s`, `.`,
//! ASCII `\w`, UTF-16 `slice`).
//!
//! One thing the terminal cannot reproduce: the desktop typesets `$…$` with the editor's KaTeX
//! and exports MathML. Here math takes the branch the original takes when the editor produced
//! no `<math>` element — the LaTeX source in a `<code>` — so the text is never lost.

use std::sync::LazyLock;

use crate::knowledge::{NoteIndex, embedded_content};
use crate::refine::js::{fancy_re, re, trim_end};
use crate::text::{collapse_js_space, is_js_space, js_trim};

#[cfg(test)]
mod golden;

/// `escapeHtml`.
fn escape_html(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 8);
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            other => out.push(other),
        }
    }
    out
}

/// `renderMath`, on the branch without a `<math>` element (see the module comment).
fn render_math(latex: &str, display: bool) -> String {
    let marker = if display { "$$" } else { "$" };
    format!("<code>{}</code>", escape_html(&format!("{marker}{latex}{marker}")))
}

/// `String(number)` for a size read by `Number(digits)`: the shortest digits that read back,
/// plain up to 1e21, then exponent form.
fn js_number(value: f64) -> String {
    if value.is_infinite() {
        return "Infinity".to_owned();
    }
    if value < 1e21 {
        return format!("{value}");
    }
    let text = format!("{value:e}");
    text.replacen('e', "e+", 1)
}

re!(SIZE_SUFFIX, r"^\s*(\d+)(?:x(\d+))?\s*$");

/// `parseEmbedAlt` (`notesEngine/embedSize.ts`): `label|640` or `label|640x480`.
fn parse_embed_alt(alt: &str) -> (&str, Option<f64>, Option<f64>) {
    let none = (alt, None, None);
    let Some(pipe) = alt.rfind('|') else { return none };
    let Some(size) = SIZE_SUFFIX.captures(&alt[pipe + 1..]) else { return none };
    let number =
        |group: usize| size.get(group).map(|digits| digits.as_str().parse::<f64>().unwrap_or(f64::NAN));
    let (Some(width), height) = (number(1), number(2)) else { return none };
    if width.is_nan() || width <= 0.0 || height.is_some_and(|height| height.is_nan() || height <= 0.0) {
        return none;
    }
    (trim_end(&alt[..pipe]), Some(width), height)
}

/// `attachmentKind('', name) === 'video'` (`notesEngine/attachmentTypes.ts`): the text after
/// the last dot of the name, before any query or fragment. (The original looks the extension up
/// in a plain object, so `a.constructor` throws there; here it is simply not a video.)
fn is_video(name: &str) -> bool {
    let base = name.split(['?', '#']).next().unwrap_or("");
    let extension = base.rsplit('.').next().unwrap_or("").to_lowercase();
    matches!(extension.as_str(), "mp4" | "m4v" | "mov" | "webm" | "ogv")
}

re!(IMAGE, r"!\[([^\]]*)\]\(([^)\s]+)(?:\s+&quot;(.*?)&quot;)?\)");
re!(LINK, r"\[([^\]]+)\]\(([^)\s]+)\)");
re!(STRONG, r"\*\*([^*]+)\*\*");
re!(DEL, r"~~([^~]+)~~");
re!(MARK, r"==([^=]+)==");
re!(WIKI, r"\[\[([^\]|]+)(?:\|([^\]]+))?\]\]");
re!(FOOTNOTE_REF, r"\[\^([A-Za-z0-9_-]+)\]");
re!(EM_STAR, r"\*([^*\n]+)\*");
fancy_re!(EM_UNDERSCORE, r"(^|[^A-Za-z0-9_])_([^_\n]+)_(?=[^A-Za-z0-9_]|$)");
re!(PDF_NAME, r"(?i)\.pdf(?:#|$)");

/// `renderEmphasis`: inline emphasis, links and images on a segment that holds no code.
fn render_emphasis(segment: &str) -> String {
    let s = escape_html(segment);
    let s = IMAGE.replace_all(&s, |m: &regex::Captures<'_>| {
        let (label, width, height) = parse_embed_alt(&m[1]);
        let url = &m[2];
        let title = m.get(3).map(|title| title.as_str());
        if title == Some("video") || is_video(label) || is_video(url) {
            return format!("<a href=\"{url}\">{label} · Open original video</a>");
        }
        let open = title.and_then(|title| title.strip_prefix("open:"));
        if open.is_some() || PDF_NAME.is_match(label) || PDF_NAME.is_match(url) {
            let target = open.unwrap_or(url);
            let size = width.map(|width| format!(" data-width=\"{}\"", js_number(width))).unwrap_or_default();
            return format!("<span data-pdf=\"{target}\"{size}><a href=\"{target}\">{label}</a></span>");
        }
        let mut size = String::new();
        if let Some(width) = width {
            size.push_str(&format!(" width=\"{}\"", js_number(width)));
        }
        if let Some(height) = height {
            size.push_str(&format!(" height=\"{}\"", js_number(height)));
        }
        format!("<img alt=\"{label}\" src=\"{url}\"{size} />")
    });
    let s = LINK.replace_all(&s, |m: &regex::Captures<'_>| format!("<a href=\"{}\">{}</a>", &m[2], &m[1]));
    let s = STRONG.replace_all(&s, |m: &regex::Captures<'_>| format!("<strong>{}</strong>", &m[1]));
    let s = DEL.replace_all(&s, |m: &regex::Captures<'_>| format!("<del>{}</del>", &m[1]));
    let s = MARK.replace_all(&s, |m: &regex::Captures<'_>| format!("<mark>{}</mark>", &m[1]));
    let s = WIKI.replace_all(&s, |m: &regex::Captures<'_>| {
        format!("<span class=\"note-reference\">{}</span>", m.get(2).map_or(&m[1], |alias| alias.as_str()))
    });
    let s = FOOTNOTE_REF
        .replace_all(&s, |m: &regex::Captures<'_>| format!("<sup><a href=\"#fn-{0}\">{0}</a></sup>", &m[1]));
    let s = EM_STAR.replace_all(&s, |m: &regex::Captures<'_>| format!("<em>{}</em>", &m[1]));
    EM_UNDERSCORE
        .replace_all(&s, |m: &fancy_regex::Captures<'_>| format!("{}<em>{}</em>", &m[1], &m[2]))
        .into_owned()
}

re!(INLINE_LITERAL, r"`[^`]+`|\$[^$\n]+\$");

/// `renderInline`: inline code and inline math are cut out first, so no emphasis rule sees them.
fn render_inline(text: &str) -> String {
    let mut out = String::new();
    let mut from = 0;
    for literal in INLINE_LITERAL.find_iter(text) {
        out.push_str(&render_emphasis(&text[from..literal.start()]));
        let part = literal.as_str();
        let inner = &part[1..part.len() - 1];
        if part.starts_with('`') {
            out.push_str(&format!("<code>{}</code>", escape_html(inner)));
        } else {
            out.push_str(&render_math(inner, false));
        }
        from = literal.end();
    }
    out.push_str(&render_emphasis(&text[from..]));
    out
}

/// `renderLines`: every newline of a paragraph or quote stays a line break (WAB-194).
fn render_lines(lines: &[&str]) -> String {
    lines.iter().map(|line| render_inline(line)).collect::<Vec<_>>().join("<br />")
}

/// `splitTableRow` (`notesEngine/tables.ts`).
fn split_table_row(text: &str) -> Vec<String> {
    let mut value = js_trim(text);
    value = value.strip_prefix('|').unwrap_or(value);
    if let Some(rest) = value.strip_suffix('|')
        && !rest.ends_with('\\')
    {
        value = rest;
    }
    let chars: Vec<char> = value.chars().collect();
    let pair = |i: usize, c: char| chars[i] == c && chars.get(i + 1) == Some(&c);
    let mut cells = Vec::new();
    let (mut current, mut code, mut brackets) = (String::new(), false, 0usize);
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if c == '\\' && i + 1 < chars.len() {
            current.push(c);
            current.push(chars[i + 1]);
            i += 2;
            continue;
        }
        if c == '`' {
            code = !code;
        }
        if !code && pair(i, '[') {
            brackets += 1;
        }
        if !code && pair(i, ']') {
            brackets = brackets.saturating_sub(1);
        }
        if c == '|' && !code && brackets == 0 {
            cells.push(js_trim(&current).to_owned());
            current.clear();
        } else {
            current.push(c);
        }
        i += 1;
    }
    cells.push(js_trim(&current).to_owned());
    cells
}

re!(TABLE_FENCE, r"^\s*(`{3,}|~{3,})");
re!(TABLE_SEPARATOR, r"^:?-{3,}:?$");

struct Table {
    rows: Vec<Vec<String>>,
    align: Vec<&'static str>,
    /// How many lines it takes: header, separator, rows.
    lines: usize,
}

/// `findMarkdownTables(rest).find(t => t.from === 0)`: the table that starts on the first of
/// these lines, when there is one. Only the first line can start at offset 0, so the rest of
/// the original's scan is not needed.
fn table_at(lines: &[&str]) -> Option<Table> {
    let header = lines[0];
    if TABLE_FENCE.is_match(header) || !header.contains('|') {
        return None;
    }
    let separators = split_table_row(lines.get(1).copied().unwrap_or(""));
    if !separators.iter().all(|cell| TABLE_SEPARATOR.is_match(cell)) {
        return None;
    }
    let align = separators
        .iter()
        .map(|cell| match (cell.starts_with(':'), cell.ends_with(':')) {
            (true, true) => "center",
            (_, true) => "right",
            _ => "left",
        })
        .collect();
    let mut rows = vec![split_table_row(header)];
    let mut taken = 2;
    while let Some(line) = lines.get(taken)
        && !js_trim(line).is_empty()
        && line.contains('|')
    {
        rows.push(split_table_row(line));
        taken += 1;
    }
    Some(Table { rows, align, lines: taken })
}

fn table_html(table: &Table) -> String {
    let mut out = String::from("<table>");
    for (r, row) in table.rows.iter().enumerate() {
        out.push_str("<tr>");
        let tag = if r == 0 { "th" } else { "td" };
        for (c, cell) in row.iter().enumerate() {
            let align = table.align.get(c).copied().unwrap_or("left");
            out.push_str(&format!("<{tag} style=\"text-align:{align}\">{}</{tag}>", render_inline(cell)));
        }
        out.push_str("</tr>");
    }
    out.push_str("</table>");
    out
}

/// `/(`{3,}…|~{3,}…|`+[^`]*`+|%%[\s\S]*?(?:%%|$))/g`: fenced and inline code is kept, an
/// Obsidian comment goes. Written for the `regex` crate directly (`[\s\S]` is `(?s:.)`).
static LITERAL_OR_COMMENT: LazyLock<regex::Regex> = LazyLock::new(|| {
    regex::Regex::new(
        r"`{3,}[^\n]*\n(?s:.)*?\n`{3,}|~{3,}[^\n]*\n(?s:.)*?\n~{3,}|`+[^`]*`+|%%(?s:.)*?(?:%%|\z)",
    )
    .expect("the comment pattern compiles")
});

re!(EMBED_LINE, r"^!\[\[([^\]]+)\]\]$");
re!(CALLOUT_HEAD, r"^>\s*\[!([A-Za-z0-9_-]+)\]");
re!(CALLOUT, r"^>\s*\[!([A-Za-z0-9_-]+)\][+-]?\s*(.*)$");
re!(QUOTE_MARK, r"^>\s?");
re!(FOOTNOTE, r"^\[\^([A-Za-z0-9_-]+)\]:\s*(.*)$");
re!(HEADING, r"^(#{1,6})\s+(.*)$");
re!(BULLET, r"^\s*[-*+]\s+");
re!(TASK, r"^\[([ xX])\]\s+(.*)$");
re!(NUMBERED, r"^\s*\d+\.\s+");

/// `/^\s*([-*_])(\s*\1){2,}\s*$/`: three or more of one rule character and nothing but space.
fn is_rule(line: &str) -> bool {
    let mut marks = line.chars().filter(|c| !is_js_space(*c));
    let Some(first) = marks.next() else { return false };
    matches!(first, '-' | '*' | '_') && marks.clone().all(|c| c == first) && marks.count() >= 2
}

fn without_quote_mark(line: &str) -> &str {
    QUOTE_MARK.find(line).map_or(line, |mark| &line[mark.end()..])
}

/// How deep `![[note]]` embeds are followed.
const EMBED_DEPTH: usize = 4;

/// `markdownToHtml(md, notes, sourceId, trail)`. `index` is the index of `notes` (the original
/// builds it on every call); an empty one leaves `![[…]]` lines as text, as an empty `notes`
/// does there. `trail` is the ids of the notes already being embedded.
pub fn markdown_to_html(md: &str, index: &NoteIndex, source_id: &str, trail: &[String]) -> String {
    let cleaned = LITERAL_OR_COMMENT.replace_all(md, |m: &regex::Captures<'_>| {
        if m[0].starts_with("%%") { String::new() } else { m[0].to_owned() }
    });
    let cleaned = cleaned.replace("\r\n", "\n");
    let lines: Vec<&str> = cleaned.split('\n').collect();
    let mut out: Vec<String> = Vec::new();
    let mut paragraph: Vec<&str> = Vec::new();
    let mut i = 0;

    fn flush(paragraph: &mut Vec<&str>, out: &mut Vec<String>) {
        if !paragraph.is_empty() {
            out.push(format!("<p>{}</p>", render_lines(paragraph)));
            paragraph.clear();
        }
    }

    while i < lines.len() {
        let line = lines[i];

        if line.starts_with("```") {
            flush(&mut paragraph, &mut out);
            i += 1;
            let from = i;
            while i < lines.len() && !lines[i].starts_with("```") {
                i += 1;
            }
            let code = lines[from..i].join("\n");
            i += 1; // the closing fence
            out.push(format!("<pre><code>{}</code></pre>", escape_html(&code)));
            continue;
        }

        if !index.is_empty()
            && let Some(embed) = EMBED_LINE.captures(js_trim(line))
        {
            flush(&mut paragraph, &mut out);
            let result =
                embedded_content(index, source_id, embed.get(1).map_or("", |target| target.as_str()));
            match result.note {
                Some(note) if !trail.contains(&note.id) && trail.len() < EMBED_DEPTH => {
                    let mut deeper = trail.to_vec();
                    deeper.push(note.id.clone());
                    out.push(format!(
                        "<section class=\"note-embed\"><strong>{}</strong>{}</section>",
                        escape_html(&note.title),
                        markdown_to_html(&result.content, index, &note.id, &deeper)
                    ));
                }
                Some(note) => out
                    .push(format!("<p>{}</p>", escape_html(&format!("Circular note embed: {}", note.title)))),
                None => out.push(format!("<p>{}</p>", escape_html(&result.content))),
            }
            i += 1;
            continue;
        }

        if CALLOUT_HEAD.is_match(line) {
            flush(&mut paragraph, &mut out);
            // The original dereferences this match unchecked; a title holding a bare line
            // separator fails it there. Here such a callout is titled by its kind.
            let head = CALLOUT.captures(line);
            let kind = CALLOUT_HEAD.captures(line).and_then(|m| m.get(1)).map_or("", |kind| kind.as_str());
            let title = head.as_ref().and_then(|m| m.get(2)).map_or("", |title| title.as_str());
            i += 1;
            let from = i;
            while i < lines.len() && lines[i].starts_with('>') {
                i += 1;
            }
            let quote =
                lines[from..i].iter().map(|line| without_quote_mark(line)).collect::<Vec<_>>().join("\n");
            out.push(format!(
                "<aside class=\"callout\"><strong>{}</strong>{}</aside>",
                escape_html(if title.is_empty() { kind } else { title }),
                markdown_to_html(&quote, index, source_id, trail)
            ));
            continue;
        }

        if js_trim(line) == "$$" {
            flush(&mut paragraph, &mut out);
            i += 1;
            let from = i;
            while i < lines.len() && js_trim(lines[i]) != "$$" {
                i += 1;
            }
            out.push(render_math(&lines[from..i].join("\n"), true));
            i += 1;
            continue;
        }

        if let Some(footnote) = FOOTNOTE.captures(line) {
            flush(&mut paragraph, &mut out);
            let id = escape_html(&footnote[1]);
            out.push(format!(
                "<p class=\"footnote\" id=\"fn-{id}\"><sup>{id}</sup> {}</p>",
                render_inline(&footnote[2])
            ));
            i += 1;
            continue;
        }

        if let Some(table) = table_at(&lines[i..]) {
            flush(&mut paragraph, &mut out);
            out.push(table_html(&table));
            i += table.lines;
            continue;
        }

        if js_trim(line).is_empty() {
            flush(&mut paragraph, &mut out);
            i += 1;
            continue;
        }

        if let Some(heading) = HEADING.captures(line) {
            flush(&mut paragraph, &mut out);
            let level = heading[1].len();
            out.push(format!("<h{level}>{}</h{level}>", render_inline(js_trim(&heading[2]))));
            i += 1;
            continue;
        }

        if is_rule(line) {
            flush(&mut paragraph, &mut out);
            out.push("<hr />".to_owned());
            i += 1;
            continue;
        }

        if line.starts_with('>') {
            flush(&mut paragraph, &mut out);
            let from = i;
            while i < lines.len() && lines[i].starts_with('>') {
                i += 1;
            }
            let quote: Vec<&str> = lines[from..i].iter().map(|line| without_quote_mark(line)).collect();
            out.push(format!("<blockquote>{}</blockquote>", render_lines(&quote)));
            continue;
        }

        if BULLET.is_match(line) {
            flush(&mut paragraph, &mut out);
            let mut items = String::new();
            while i < lines.len()
                && let Some(marker) = BULLET.find(lines[i])
            {
                let body = &lines[i][marker.end()..];
                match TASK.captures(body) {
                    Some(task) => {
                        let checked = if task[1].eq_ignore_ascii_case("x") { " checked" } else { "" };
                        items.push_str(&format!(
                            "<li class=\"task\"><input type=\"checkbox\" disabled{checked} /> {}</li>",
                            render_inline(&task[2])
                        ));
                    }
                    None => items.push_str(&format!("<li>{}</li>", render_inline(body))),
                }
                i += 1;
            }
            out.push(format!("<ul>{items}</ul>"));
            continue;
        }

        if NUMBERED.is_match(line) {
            flush(&mut paragraph, &mut out);
            let mut items = String::new();
            while i < lines.len()
                && let Some(marker) = NUMBERED.find(lines[i])
            {
                items.push_str(&format!("<li>{}</li>", render_inline(&lines[i][marker.end()..])));
                i += 1;
            }
            out.push(format!("<ol>{items}</ol>"));
            continue;
        }

        paragraph.push(js_trim(line));
        i += 1;
    }

    flush(&mut paragraph, &mut out);
    out.join("\n")
}

re!(FILE_NAME_FORBIDDEN, r#"[/\\?%*:|"<>]"#);

/// `sanitizeFileName`: a note title as a file name, at most 80 UTF-16 units, never empty.
/// (Where the original's `slice(0, 80)` would cut an astral character in half and keep the
/// half, this drops it: a file name cannot hold a lone surrogate.)
pub fn sanitize_file_name(name: &str) -> String {
    let cleaned = collapse_js_space(&FILE_NAME_FORBIDDEN.replace_all(name, ""));
    let mut out = String::new();
    let mut units = 0;
    for c in js_trim(&cleaned).chars() {
        units += c.len_utf16();
        if units > 80 {
            break;
        }
        out.push(c);
    }
    if out.is_empty() { "note".to_owned() } else { out }
}

/// The document around the body, as `buildNoteHtml` writes it: no remote font or stylesheet,
/// so the print needs no network.
const DOCUMENT_HEAD: &str = "<!doctype html>\n<html>\n<head>\n<meta charset=\"utf-8\" />\n<title>";
const DOCUMENT_STYLE: &str = r#"</title>
<style>
  @page { margin: 24mm 18mm; }
  * { box-sizing: border-box; }
  body {
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Helvetica, Arial, sans-serif;
    color: #1a1a1a;
    line-height: 1.6;
    font-size: 12pt;
    margin: 0;
  }
  h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.4em 0 0.5em; }
  h1 { font-size: 20pt; } h2 { font-size: 16pt; } h3 { font-size: 14pt; }
  p { margin: 0.6em 0; }
  a { color: #2563eb; text-decoration: none; }
  code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 90%;
    background: #f3f3f3; padding: 1px 4px; border-radius: 3px; }
  pre { background: #f6f8fa; border: 1px solid #e5e7eb; border-radius: 6px;
    padding: 12px; overflow-x: auto; }
  pre code { background: none; padding: 0; }
  blockquote { margin: 0.8em 0; padding: 2px 14px; border-left: 3px solid #d1d5db; color: #555; }
  ul, ol { margin: 0.6em 0; padding-left: 1.5em; }
  li { margin: 0.2em 0; }
  li.task { list-style: none; margin-left: -1.2em; }
  li.task input { margin-right: 6px; }
  hr { border: none; border-top: 1px solid #ddd; margin: 1.5em 0; }
  img { max-width: 100%; }
  table { border-collapse: collapse; width: 100%; margin: 12px 0; }
  td, th { border: 1px solid #ccc; padding: 8px; }
  th { background: #f2f2f5; }
  .callout, .note-embed { border-left: 3px solid #a78bfa; background: #f7f5fb; padding: 12px; margin: 12px 0; }
  .footnote { font-size: 10pt; }
  math[display=block] { margin: 16px 0; }
  .note-reference { color: #6748bb; }
</style>
</head>
<body>
<main>"#;
const DOCUMENT_TAIL: &str = "</main>\n</body>\n</html>";

/// `buildNoteHtml(note, notes)`: the whole document for one note. `index` is the index of
/// every note an embed may reach.
pub fn build_note_html(id: &str, title: &str, content: &str, index: &NoteIndex) -> String {
    let body = markdown_to_html(content, index, id, &[id.to_owned()]);
    [DOCUMENT_HEAD, &escape_html(title), DOCUMENT_STYLE, &body, DOCUMENT_TAIL].concat()
}
