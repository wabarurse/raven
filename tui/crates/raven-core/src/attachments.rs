//! Attachments as text: what kind a file is, how it is written into a note, how an embed's
//! size is kept in its alt text, and how a place in a PDF is linked.
//!
//! Ports of `shared/notesEngine/src/{attachmentTypes,embedSize,fileUrls,attachments}.ts` and of
//! the placeholder texts of `fileEmbedExtension.ts`, held to the originals by
//! `tui/golden/attachments.ts`. No IO: bytes, the blob cache and the clipboard are the app's.

/// Videos larger than this are refused (`MAX_VIDEO_BYTES`): the sync blob endpoint's limit.
pub const MAX_VIDEO_BYTES: u64 = 64 * 1024 * 1024;
pub const VIDEO_TOO_LARGE: &str = "videos must be 64 mb or smaller.";
/// The smallest size a resize writes (`MIN_EMBED_PX`).
pub const MIN_EMBED_PX: u32 = 80;
pub const BAD_FILE_NAME: &str = "use a file name without slashes or control characters.";
pub const FILE_GONE: &str = "this attachment is unavailable.";
/// What stands in for bytes that are not in the blob cache (M11).
pub const UNAVAILABLE: &str = "attachment unavailable. retry when connected.";

/// What the desktop puts before a PDF's name in its embed (U+1F4C4, `![<it> r.pdf](u "open:u")`,
/// `attachments.ts`). It is the notes' shared markdown, so raven writes it too; on screen it is
/// never drawn (the card's icon, `crate::icons::Icon::Pdf`, says what the file is).
pub const PDF_MARK: &str = "\u{1f4c4}";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Kind {
    Image,
    Video,
    Pdf,
}

impl Kind {
    pub const fn name(self) -> &'static str {
        match self {
            Self::Image => "image",
            Self::Video => "video",
            Self::Pdf => "pdf",
        }
    }
}

const TYPES: &[(&str, &str)] = &[
    ("pdf", "application/pdf"),
    ("png", "image/png"),
    ("jpg", "image/jpeg"),
    ("jpeg", "image/jpeg"),
    ("gif", "image/gif"),
    ("webp", "image/webp"),
    ("svg", "image/svg+xml"),
    ("avif", "image/avif"),
    ("mp4", "video/mp4"),
    ("m4v", "video/mp4"),
    ("mov", "video/quicktime"),
    ("webm", "video/webm"),
    ("ogv", "video/ogg"),
];

/// `inferredMime`: a real MIME type wins; otherwise the name's extension decides.
pub fn inferred_mime(name: &str, mime: &str) -> String {
    if !mime.is_empty() && !mime.eq_ignore_ascii_case("application/octet-stream") {
        return mime.to_lowercase();
    }
    let path = name.split(['?', '#']).next().unwrap_or("");
    let ext = path.rsplit('.').next().unwrap_or("").to_lowercase();
    TYPES
        .iter()
        .find(|(known, _)| *known == ext)
        .map_or("application/octet-stream", |(_, mime)| mime)
        .to_owned()
}

/// `attachmentKind`: what the app can show a file as, if anything.
pub fn attachment_kind(mime: &str, name: &str) -> Option<Kind> {
    let mime = inferred_mime(name, mime);
    if mime.starts_with("video/") {
        Some(Kind::Video)
    } else if mime.starts_with("image/") {
        Some(Kind::Image)
    } else if mime == "application/pdf" {
        Some(Kind::Pdf)
    } else {
        None
    }
}

// --- embed size (embedSize.ts) -----------------------------------------------------------------

/// An embed's alt text, split into its label and the size kept after the last `|`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EmbedAlt {
    pub label: String,
    pub width: Option<u32>,
    pub height: Option<u32>,
}

/// `parseEmbedAlt`: `label|W` or `label|WxH`; anything that is not a size stays in the label.
pub fn parse_embed_alt(alt: &str) -> EmbedAlt {
    let none = || EmbedAlt { label: alt.to_owned(), width: None, height: None };
    let Some(pipe) = alt.rfind('|') else { return none() };
    let suffix = alt[pipe + 1..].trim_matches(is_js_space);
    let (width, height) = match suffix.split_once('x') {
        Some((width, height)) => (width, Some(height)),
        None => (suffix, None),
    };
    let number = |digits: &str| {
        (!digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit()))
            .then(|| digits.parse::<u32>().unwrap_or(u32::MAX))
    };
    let Some(width) = number(width).filter(|&width| width > 0) else { return none() };
    let height = match height.map(number) {
        None => None,
        Some(Some(height)) if height > 0 => Some(height),
        Some(_) => return none(),
    };
    EmbedAlt { label: alt[..pipe].trim_end_matches(is_js_space).to_owned(), width: Some(width), height }
}

/// What JavaScript's `\s` and `trim` take for white space.
fn is_js_space(c: char) -> bool {
    c.is_whitespace() || c == '\u{feff}'
}

/// `formatEmbedAlt`. A height without a width is dropped.
pub fn format_embed_alt(label: &str, width: Option<u32>, height: Option<u32>) -> String {
    match (width.filter(|&w| w > 0), height.filter(|&h| h > 0)) {
        (None, _) => label.to_owned(),
        (Some(width), None) => format!("{label}|{width}"),
        (Some(width), Some(height)) => format!("{label}|{width}x{height}"),
    }
}

/// `withEmbedSize`: rewrites the size of one `![alt](src …)` or `![[file:id|alt]]` string.
/// Text that is not an embed comes back untouched; no size removes the suffix.
pub fn with_embed_size(markdown: &str, width: Option<u32>, height: Option<u32>) -> String {
    if let Some(inner) = markdown.strip_prefix("![[file:").and_then(|rest| rest.strip_suffix("]]"))
        && !inner.is_empty()
        && !inner.starts_with('|')
    {
        let (target, alt) = inner.split_once('|').unwrap_or((inner, ""));
        if !target.contains(']') && !alt.contains(']') {
            let label = parse_embed_alt(alt).label;
            return format!("![[file:{target}|{}]]", format_embed_alt(&label, width, height));
        }
    }
    let Some(rest) = markdown.strip_prefix("![") else { return markdown.to_owned() };
    let Some(close) = rest.find(']') else { return markdown.to_owned() };
    if !rest[close + 1..].starts_with('(') {
        return markdown.to_owned();
    }
    let label = parse_embed_alt(&rest[..close]).label;
    format!("![{}]{}", format_embed_alt(&label, width, height), &rest[close + 1..])
}

// --- URLs and ids (fileUrls.ts, attachments.ts) ------------------------------------------------

pub fn stable_file_url(base: &str, id: &str) -> String {
    format!("{base}/api/files/{id}/content")
}

pub fn stable_thumbnail_url(base: &str, id: &str) -> String {
    format!("{base}/api/files/{id}/thumbnail")
}

fn is_word(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_' || b == b'-'
}

/// `attachmentId`: the file a `file:id` target or a file URL (on any server) names.
pub fn attachment_id(url: &str) -> Option<&str> {
    if let Some(rest) = url.strip_prefix("file:") {
        let end = rest.bytes().position(|b| !is_word(b)).unwrap_or(rest.len());
        if end > 0 && (end == rest.len() || rest.as_bytes()[end] == b'#') {
            return Some(&rest[..end]);
        }
    }
    let lower = url.to_ascii_lowercase();
    let mut from = 0;
    while let Some(found) = lower[from..].find("files/") {
        let at = from + found;
        from = at + 1;
        // `/files/` or `/api/files/`.
        if at == 0 || lower.as_bytes()[at - 1] != b'/' {
            continue;
        }
        let id_start = at + "files/".len();
        let id_len = lower.as_bytes()[id_start..].iter().position(|&b| !is_word(b)).unwrap_or(0);
        if id_len == 0 {
            continue;
        }
        let Some(tail) = lower[id_start + id_len..].strip_prefix('/') else { continue };
        let name_len = if tail.starts_with("content") {
            "content".len()
        } else if let Some(ext) = tail.strip_prefix("original.") {
            let ext_len = ext.bytes().take_while(|b| b.is_ascii_lowercase() || b.is_ascii_digit()).count();
            if ext_len == 0 {
                continue;
            }
            "original.".len() + ext_len
        } else {
            continue;
        };
        if matches!(tail.as_bytes().get(name_len), None | Some(b'?' | b'#')) {
            return Some(&url[id_start..id_start + id_len]);
        }
    }
    None
}

/// A place in a PDF: a page, and optionally a selection (offsets in the page's text) and its text.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Position {
    pub page: u32,
    pub selection: Option<(u32, u32)>,
    pub text: Option<String>,
}

impl Position {
    pub const fn page(page: u32) -> Self {
        Self { page, selection: None, text: None }
    }
}

/// `application/x-www-form-urlencoded`, as `URLSearchParams.toString()` writes a value.
fn form_encode(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for byte in text.bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'*' | b'-' | b'.' | b'_' => out.push(byte as char),
            b' ' => out.push('+'),
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

fn form_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut at = 0;
    while at < bytes.len() {
        let hex = |b: u8| (b as char).to_digit(16);
        match bytes[at] {
            b'+' => out.push(b' '),
            b'%' if at + 2 < bytes.len() && hex(bytes[at + 1]).is_some() && hex(bytes[at + 2]).is_some() => {
                out.push((hex(bytes[at + 1]).unwrap_or(0) * 16 + hex(bytes[at + 2]).unwrap_or(0)) as u8);
                at += 2;
            }
            byte => out.push(byte),
        }
        at += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// `attachmentPosition`: the `#page=N&selection=a,b&text=…` of a file link. Page 1 by default.
pub fn attachment_position(url: &str) -> Position {
    let fragment = url.split_once('#').map_or("", |(_, fragment)| fragment);
    let param = |name: &str| {
        fragment.split('&').find_map(|pair| {
            let (key, value) = pair.split_once('=').unwrap_or((pair, ""));
            (form_decode(key) == name).then(|| form_decode(value))
        })
    };
    let plain = |digits: &str| {
        (!digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit()))
            .then(|| digits.parse::<u32>().ok())?
    };
    let page = param("page").and_then(|value| plain(&value)).filter(|&page| page > 0).unwrap_or(1);
    let selection = param("selection").and_then(|value| {
        let (from, to) = value.split_once(',')?;
        let (from, to) = (plain(from)?, plain(to)?);
        (to > from).then_some((from, to))
    });
    Position { page, selection, text: param("text").filter(|text| !text.is_empty()) }
}

/// `cleanLabel`: a file name that cannot end the brackets it is written into.
pub fn clean_label(name: &str) -> String {
    let spaced: String =
        name.chars().map(|c| if matches!(c, '[' | ']' | '|' | '\r' | '\n') { ' ' } else { c }).collect();
    spaced.trim_matches(is_js_space).to_owned()
}

/// `attachmentLink`: `[[file:id#page=2&selection=3,9&text=…|name, page 2]]`, or a markdown link
/// when `src` names no file.
pub fn attachment_link(src: &str, label: &str, position: Option<&Position>) -> String {
    let mut params: Vec<String> = Vec::new();
    if let Some(position) = position {
        params.push(format!("page={}", position.page));
        if let Some((from, to)) = position.selection {
            params.push(format!("selection={}", form_encode(&format!("{from},{to}"))));
        }
        if let Some(text) = position.text.as_deref().filter(|text| !text.is_empty()) {
            params.push(format!("text={}", form_encode(text)));
        }
    }
    let suffix = if params.is_empty() { String::new() } else { format!("#{}", params.join("&")) };
    let mut shown = clean_label(label);
    if let Some(position) = position {
        shown.push_str(&format!(", page {}", position.page));
    }
    match attachment_id(src) {
        Some(id) => format!("[[file:{id}{suffix}|{shown}]]"),
        None => format!("[{shown}]({}{suffix})", src.split('#').next().unwrap_or("")),
    }
}

/// `'> ' + text.replace(/\n/g, '\n> ') + '\n\n' + link`: what "copy quote with link" copies.
pub fn quote_with_link(text: &str, link: &str) -> String {
    format!("> {}\n\n{link}", text.replace('\n', "\n> "))
}

/// `attachmentMarkdown`: how a file is written into a note.
pub fn attachment_markdown(name: &str, url: &str, mime: &str) -> String {
    let label = clean_label(name);
    let mut encoded = String::with_capacity(url.len());
    for c in url.chars() {
        if is_js_space(c) {
            let mut utf8 = [0u8; 4];
            for byte in c.encode_utf8(&mut utf8).bytes() {
                encoded.push_str(&format!("%{byte:02X}"));
            }
        } else {
            encoded.push(c);
        }
    }
    if attachment_kind(mime, name) == Some(Kind::Video) {
        return format!("![{label}]({encoded} \"video\")");
    }
    let is_pdf = mime == "application/pdf" || name.to_ascii_lowercase().ends_with(".pdf");
    if is_pdf {
        format!("![{PDF_MARK} {label}]({encoded} \"open:{encoded}\")")
    } else {
        format!("![{label}]({encoded})")
    }
}

/// The line that holds an upload's place until it is done (`fileEmbedExtension.ts`).
pub fn upload_placeholder(token: &str, name: &str) -> String {
    format!("<!--upload:{token}-->![Uploading {name}…]()\n")
}

/// What replaces the placeholder when the upload fails.
pub fn upload_failed(name: &str, reason: &str) -> String {
    let reason = if reason.is_empty() { String::new() } else { format!(": {reason}") };
    let label: String = format!("upload failed: {name}{reason}")
        .chars()
        .map(|c| if matches!(c, '[' | ']' | '\r' | '\n') { ' ' } else { c })
        .collect();
    format!("![{label}]()\n")
}

/// `renameFile`'s rule: trimmed, not empty, no slashes and no control characters.
pub fn valid_file_name(name: &str) -> Result<String, &'static str> {
    let trimmed = name.trim_matches(is_js_space);
    if trimmed.is_empty() || trimmed.chars().any(|c| c < '\u{20}' || c == '/' || c == '\\') {
        return Err(BAD_FILE_NAME);
    }
    Ok(trimmed.to_owned())
}

// --- embeds in a line --------------------------------------------------------------------------

/// One `![alt](src "title")` of a line. Offsets are bytes into the line.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Embed {
    pub start: usize,
    pub end: usize,
    /// The alt text as written, size suffix included; `alt_start` is where it begins.
    pub alt: String,
    pub alt_start: usize,
    pub src: String,
    pub title: Option<String>,
}

impl Embed {
    /// The file this embed shows, when its source is a file URL.
    pub fn file_id(&self) -> Option<&str> {
        attachment_id(&self.src)
    }

    /// What the source says the file is: a `"video"` title, an `"open:…"` one a PDF, else an image.
    pub fn kind(&self) -> Kind {
        if self.title.as_deref() == Some("video") {
            Kind::Video
        } else if self.title.as_deref().is_some_and(|title| title.starts_with("open:")) {
            Kind::Pdf
        } else {
            Kind::Image
        }
    }

    /// The label without the size and without the PDF's [`PDF_MARK`].
    pub fn name(&self) -> String {
        let label = parse_embed_alt(&self.alt).label;
        label.strip_prefix(PDF_MARK).map_or(label.as_str(), str::trim_start).to_owned()
    }
}

/// The image embeds of one line, left to right. Code spans are not looked into by the caller's
/// inline pass; this scanner only skips an escaped `!`.
pub fn embeds_in(line: &str) -> Vec<Embed> {
    let bytes = line.as_bytes();
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(offset) = line[at..].find("![") {
        let start = at + offset;
        at = start + 2;
        if start > 0 && bytes[start - 1] == b'\\' {
            continue;
        }
        let Some(close) = line[at..].find(']') else { break };
        let alt_end = at + close;
        if bytes.get(alt_end + 1) != Some(&b'(') {
            continue;
        }
        let Some(paren) = line[alt_end + 2..].find(')') else { continue };
        let inside = &line[alt_end + 2..alt_end + 2 + paren];
        let (src, title) = match inside.split_once(' ') {
            Some((src, rest)) => {
                let rest = rest.trim();
                let title = rest.strip_prefix('"').and_then(|rest| rest.strip_suffix('"'));
                (src, title.map(str::to_owned))
            }
            None => (inside, None),
        };
        let end = alt_end + 2 + paren + 1;
        found.push(Embed {
            start,
            end,
            alt: line[at..alt_end].to_owned(),
            alt_start: at,
            src: src.to_owned(),
            title,
        });
        at = end;
    }
    found
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kinds_come_from_the_mime_type_or_the_name() {
        assert_eq!(attachment_kind("image/png", "x"), Some(Kind::Image));
        assert_eq!(attachment_kind("", "clip.MOV"), Some(Kind::Video));
        assert_eq!(attachment_kind("application/octet-stream", "report.pdf?x=1"), Some(Kind::Pdf));
        assert_eq!(attachment_kind("text/plain", "notes.txt"), None);
        assert_eq!(inferred_mime("a.png", "IMAGE/PNG"), "image/png");
    }

    #[test]
    fn a_size_lives_after_the_last_pipe_of_the_alt() {
        let alt = parse_embed_alt("cat|300");
        assert_eq!((alt.label.as_str(), alt.width, alt.height), ("cat", Some(300), None));
        let alt = parse_embed_alt("a|b | 640x480 ");
        assert_eq!((alt.label.as_str(), alt.width, alt.height), ("a|b", Some(640), Some(480)));
        for plain in ["cat", "cat|", "cat|0", "cat|12x0", "cat|x4", "cat|wide", "cat|1.5"] {
            assert_eq!(parse_embed_alt(plain).label, plain, "{plain}");
        }
        assert_eq!(format_embed_alt("cat", Some(120), Some(90)), "cat|120x90");
        assert_eq!(format_embed_alt("cat", None, Some(90)), "cat");
    }

    #[test]
    fn a_resize_rewrites_only_the_alt() {
        assert_eq!(with_embed_size("![cat](u)", Some(320), None), "![cat|320](u)");
        assert_eq!(with_embed_size("![cat|10x10](u \"video\")", Some(320), None), "![cat|320](u \"video\")");
        assert_eq!(with_embed_size("![cat|320](u)", None, None), "![cat](u)");
        assert_eq!(with_embed_size("![[file:abc|doc|100]]", Some(50), Some(60)), "![[file:abc|doc|50x60]]");
        assert_eq!(with_embed_size("[cat](u)", Some(320), None), "[cat](u)");
    }

    #[test]
    fn a_file_is_named_by_its_id_on_any_server() {
        let id = "0f8fad5b-d9cb-469f-a165-70867728950e";
        assert_eq!(attachment_id(&stable_file_url("http://127.0.0.1:9", id)), Some(id));
        assert_eq!(attachment_id(&format!("https://other.example/api/files/{id}/content#page=2")), Some(id));
        assert_eq!(attachment_id(&format!("http://minio/bucket/files/{id}/original.PNG?sig=1")), Some(id));
        assert_eq!(attachment_id(&format!("file:{id}#page=3")), Some(id));
        assert_eq!(attachment_id(&format!("http://x/api/files/{id}/thumbnail")), None);
        assert_eq!(attachment_id("https://example.com/cat.png"), None);
    }

    #[test]
    fn a_pdf_link_carries_page_selection_and_text() {
        let src = "http://h/api/files/abc-1/content";
        let position =
            Position { page: 2, selection: Some((4, 19)), text: Some("second page & more".to_owned()) };
        let link = attachment_link(src, "report [v2].pdf", Some(&position));
        assert_eq!(
            link,
            "[[file:abc-1#page=2&selection=4%2C19&text=second+page+%26+more|report  v2 .pdf, page 2]]"
        );
        let target = link.trim_start_matches("[[").split('|').next().unwrap_or("");
        assert_eq!(attachment_position(target), position);
        assert_eq!(attachment_position("file:x"), Position::page(1));
        assert_eq!(attachment_link(src, "a.pdf", None), "[[file:abc-1|a.pdf]]");
        assert_eq!(quote_with_link("one\ntwo", "L"), "> one\n> two\n\nL");
    }

    #[test]
    fn files_are_written_as_the_desktop_writes_them() {
        assert_eq!(
            attachment_markdown("cat.png", "http://h/api/files/i/content", "image/png"),
            "![cat.png](http://h/api/files/i/content)"
        );
        assert_eq!(attachment_markdown("clip.mp4", "u", "video/mp4"), "![clip.mp4](u \"video\")");
        assert_eq!(attachment_markdown("r.pdf", "u", "application/pdf"), "![📄 r.pdf](u \"open:u\")");
        assert_eq!(upload_placeholder("t", "a.png"), "<!--upload:t-->![Uploading a.png…]()\n");
        assert_eq!(
            upload_failed("a[1].png", VIDEO_TOO_LARGE),
            "![upload failed: a 1 .png: videos must be 64 mb or smaller.]()\n"
        );
    }

    #[test]
    fn file_names_are_trimmed_and_checked() {
        assert_eq!(valid_file_name("  Renamed report "), Ok("Renamed report".to_owned()));
        for bad in ["", "   ", "a/b", "a\\b", "a\tb"] {
            assert_eq!(valid_file_name(bad), Err(BAD_FILE_NAME), "{bad:?}");
        }
    }

    #[test]
    fn the_embeds_of_a_line_are_found_with_their_parts() {
        let line =
            "see ![cat|300](http://h/api/files/abc/content) and ![📄 r.pdf|400x600](u \"open:u\") \\![no](x)";
        let embeds = embeds_in(line);
        assert_eq!(embeds.len(), 2);
        assert_eq!(&line[embeds[0].start..embeds[0].end], "![cat|300](http://h/api/files/abc/content)");
        assert_eq!(
            (embeds[0].name().as_str(), embeds[0].file_id(), embeds[0].kind()),
            ("cat", Some("abc"), Kind::Image)
        );
        assert_eq!((embeds[1].name().as_str(), embeds[1].kind()), ("r.pdf", Kind::Pdf));
        assert_eq!(&line[embeds[1].alt_start..embeds[1].alt_start + embeds[1].alt.len()], "📄 r.pdf|400x600");
        assert_eq!(embeds_in("![v](u \"video\")")[0].kind(), Kind::Video);
        assert!(embeds_in("![broken](x").is_empty());
    }

    // --- held to the TypeScript (tui/golden/attachments.ts) -------------------------------------

    fn golden() -> serde_json::Value {
        serde_json::from_str(include_str!("../../../golden/expected/attachments.json"))
            .expect("golden parses")
    }

    fn rows(golden: &serde_json::Value, key: &str) -> Vec<serde_json::Value> {
        let rows = golden[key].as_array().unwrap_or_else(|| panic!("{key} is a list")).clone();
        assert!(!rows.is_empty(), "{key} has cases");
        rows
    }

    fn size(value: &serde_json::Value) -> Option<u32> {
        value.as_u64().map(|n| n as u32)
    }

    #[test]
    fn kinds_and_mime_types_match_the_typescript() {
        let golden = golden();
        assert_eq!(golden["constants"]["MAX_VIDEO_BYTES"].as_u64(), Some(MAX_VIDEO_BYTES));
        for row in rows(&golden, "types") {
            let (name, mime) = (row["name"].as_str().unwrap(), row["mime"].as_str().unwrap());
            assert_eq!(
                inferred_mime(name, mime),
                row["inferred"].as_str().unwrap(),
                "inferredMime({name:?}, {mime:?})"
            );
            assert_eq!(
                attachment_kind(mime, name).map(Kind::name),
                row["kind"].as_str(),
                "attachmentKind({mime:?}, {name:?})"
            );
        }
    }

    #[test]
    fn embed_sizes_match_the_typescript() {
        let golden = golden();
        for row in rows(&golden, "alts") {
            let alt = row["alt"].as_str().unwrap();
            let parsed = parse_embed_alt(alt);
            assert_eq!(parsed.label, row["label"].as_str().unwrap(), "parseEmbedAlt({alt:?}).label");
            assert_eq!(parsed.width, size(&row["width"]), "parseEmbedAlt({alt:?}).width");
            assert_eq!(parsed.height, size(&row["height"]), "parseEmbedAlt({alt:?}).height");
        }
        for row in rows(&golden, "formats") {
            let label = row["label"].as_str().unwrap();
            assert_eq!(
                format_embed_alt(label, size(&row["width"]), size(&row["height"])),
                row["alt"].as_str().unwrap(),
                "formatEmbedAlt({row})"
            );
        }
        for row in rows(&golden, "resizes") {
            let markdown = row["markdown"].as_str().unwrap();
            assert_eq!(
                with_embed_size(markdown, size(&row["width"]), size(&row["height"])),
                row["resized"].as_str().unwrap(),
                "withEmbedSize({row})"
            );
        }
    }

    #[test]
    fn ids_and_positions_match_the_typescript() {
        let golden = golden();
        for row in rows(&golden, "urls") {
            let url = row["url"].as_str().unwrap();
            assert_eq!(attachment_id(url), row["id"].as_str(), "attachmentId({url:?})");
            let position = attachment_position(url);
            let expected = &row["position"];
            assert_eq!(u64::from(position.page), expected["page"].as_u64().unwrap(), "page of {url:?}");
            let selection = expected["selection"]
                .as_array()
                .map(|pair| (size(&pair[0]).unwrap(), size(&pair[1]).unwrap()));
            assert_eq!(position.selection, selection, "selection of {url:?}");
            assert_eq!(position.text.as_deref(), expected["text"].as_str(), "text of {url:?}");
        }
        for row in rows(&golden, "ids") {
            let (base, id) = (row["base"].as_str().unwrap(), row["id"].as_str().unwrap());
            assert_eq!(stable_file_url(base, id), row["file"].as_str().unwrap());
            assert_eq!(stable_thumbnail_url(base, id), row["thumbnail"].as_str().unwrap());
        }
    }

    #[test]
    fn links_and_markdown_match_the_typescript() {
        let golden = golden();
        for row in rows(&golden, "links") {
            let (src, label) = (row["src"].as_str().unwrap(), row["label"].as_str().unwrap());
            let position = row["position"].as_object().map(|position| Position {
                page: size(&position["page"]).unwrap(),
                selection: position
                    .get("selection")
                    .and_then(|pair| pair.as_array())
                    .map(|pair| (size(&pair[0]).unwrap(), size(&pair[1]).unwrap())),
                text: position.get("text").and_then(|text| text.as_str()).map(str::to_owned),
            });
            assert_eq!(
                attachment_link(src, label, position.as_ref()),
                row["link"].as_str().unwrap(),
                "attachmentLink({row})"
            );
        }
        for row in rows(&golden, "files") {
            let (name, url, mime) = (
                row["name"].as_str().unwrap(),
                row["url"].as_str().unwrap(),
                row["mimeType"].as_str().unwrap(),
            );
            assert_eq!(
                attachment_markdown(name, url, mime),
                row["markdown"].as_str().unwrap(),
                "attachmentMarkdown({row})"
            );
        }
    }
}
