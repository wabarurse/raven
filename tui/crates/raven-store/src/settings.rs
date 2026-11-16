//! `settings.toml` (v2 plan §4): what the owner sets — the server, its token, the OpenAI key,
//! refine, display and graph — in one commented file in `~/.raven`, mode 0600. raven creates it
//! on first launch and never rewrites it afterwards, except `raven-tui settings set`, which edits
//! one line and keeps every comment.
//!
//! A file that does not parse (or holds a value of the wrong kind) keeps the last good values —
//! the defaults at launch — and says where: `settings.toml:7: server_url: expected a string`.
//! Unknown keys are warned about once and otherwise ignored.
//!
//! The environment wins for its run and is never written here (`RAVEN_API_URL`,
//! `RAVEN_API_TOKEN`, `OPENAI_API_KEY`); that resolution is the caller's.

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

use toml_edit::{Document, DocumentMut, Item, Table, Value};

use crate::token::Secret;
use crate::{Result, io_error};

/// What a fresh `~/.raven/settings.toml` holds, byte for byte (the plan's §4 text).
pub const TEMPLATE: &str = r#"# raven-tui settings. Edit with `:settings` or `raven-tui settings`; changes apply on save.
server_url = ""            # empty = the production server (http://localhost:8080 under IS_DEV)
api_token = ""             # the server's RAVEN_API_TOKEN, sent as Authorization: Bearer
openai_api_key = ""        # refine (Shift+R)

[refine]
model = "gpt-6-luna"
effort = "low"             # none | low | medium | high

[display]
images = "auto"            # auto | kitty | iterm2 | sixel | blocks | off
enter_on_attachment = "auto"   # auto | viewer | quicklook   (D7)
inline_max_rows = 24
line_numbers = "off"       # off | absolute | relative
icons = "nerd"             # nerd (Nerd Font symbols) | ascii (no symbol font needed)

[graph]                    # what the view-only graph shows (v1 G10–G13 defaults)
tags = true
attachments = false
orphans = true
labels = 1                 # 0 none, 1 hubs, 2 all
"#;

/// The file's name, as messages say it.
pub const FILE_NAME: &str = "settings.toml";

pub const EFFORTS: &[&str] = &["none", "low", "medium", "high"];
pub const IMAGES: &[&str] = &["auto", "kitty", "iterm2", "sixel", "blocks", "off"];
pub const ENTER_ON_ATTACHMENT: &[&str] = &["auto", "viewer", "quicklook"];
pub const LINE_NUMBERS: &[&str] = &["off", "absolute", "relative"];
/// `[display] icons`: `raven_core::icons::Set::NAMES`.
pub const ICONS: &[&str] = &["nerd", "ascii"];

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Refine {
    pub model: String,
    pub effort: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Display {
    pub images: String,
    pub enter_on_attachment: String,
    pub inline_max_rows: u16,
    pub line_numbers: String,
    /// `nerd` or `ascii` (`raven_core::icons`).
    pub icons: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Graph {
    pub tags: bool,
    pub attachments: bool,
    pub orphans: bool,
    pub labels: u8,
}

/// The values of `settings.toml`. Secrets print as `Secret(…)`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Settings {
    /// An http(s) origin, or empty for the default server.
    pub server_url: String,
    pub api_token: Secret,
    pub openai_api_key: Secret,
    pub refine: Refine,
    pub display: Display,
    pub graph: Graph,
}

impl Default for Settings {
    /// The template's values.
    fn default() -> Self {
        Self {
            server_url: String::new(),
            api_token: Secret::default(),
            openai_api_key: Secret::default(),
            refine: Refine { model: "gpt-6-luna".to_owned(), effort: "low".to_owned() },
            display: Display {
                images: "auto".to_owned(),
                enter_on_attachment: "auto".to_owned(),
                inline_max_rows: 24,
                line_numbers: "off".to_owned(),
                icons: "nerd".to_owned(),
            },
            graph: Graph { tags: true, attachments: false, orphans: true, labels: 1 },
        }
    }
}

/// Why the file could not be used, and where.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Problem {
    /// 1-based line, when the parser or the value knows it.
    pub line: Option<usize>,
    pub message: String,
}

impl std::fmt::Display for Problem {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self.line {
            Some(line) => write!(f, "{FILE_NAME}:{line}: {}", self.message),
            None => write!(f, "{FILE_NAME}: {}", self.message),
        }
    }
}

/// A parsed file: the values, and the keys raven does not know (`line`, `dotted.key`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Parsed {
    pub settings: Settings,
    pub unknown: Vec<(usize, String)>,
}

fn line_of(text: &str, offset: usize) -> usize {
    text.as_bytes()[..offset.min(text.len())].iter().filter(|&&byte| byte == b'\n').count() + 1
}

struct Reader<'a> {
    text: &'a str,
    unknown: Vec<(usize, String)>,
}

impl Reader<'_> {
    fn problem(&self, span: Option<std::ops::Range<usize>>, message: String) -> Problem {
        Problem { line: span.map(|span| line_of(self.text, span.start)), message }
    }

    /// The value at `key` in `table`, if there is one; `None` keeps the default.
    fn value<'t>(&self, table: &'t Table, name: &str, key: &str) -> Result2<Option<&'t Value>> {
        match table.get(key) {
            None => Ok(None),
            Some(Item::Value(value)) => Ok(Some(value)),
            Some(item) => Err(self.problem(item.span(), format!("{name}: expected a value, not a table"))),
        }
    }

    fn string(&self, table: &Table, name: &str, key: &str, into: &mut String) -> Result2<()> {
        if let Some(value) = self.value(table, name, key)? {
            match value.as_str() {
                Some(text) => text.trim().clone_into(into),
                None => return Err(self.problem(value.span(), format!("{name}: expected a string"))),
            }
        }
        Ok(())
    }

    fn choice(
        &self,
        table: &Table,
        name: &str,
        key: &str,
        allowed: &[&str],
        into: &mut String,
    ) -> Result2<()> {
        let mut found = into.clone();
        self.string(table, name, key, &mut found)?;
        if !allowed.contains(&found.as_str()) {
            let span = table.get(key).and_then(Item::span);
            return Err(self.problem(span, format!("{name}: expected one of {}", allowed.join(" | "))));
        }
        *into = found;
        Ok(())
    }

    fn bool(&self, table: &Table, name: &str, key: &str, into: &mut bool) -> Result2<()> {
        if let Some(value) = self.value(table, name, key)? {
            *into = value
                .as_bool()
                .ok_or_else(|| self.problem(value.span(), format!("{name}: expected true or false")))?;
        }
        Ok(())
    }

    fn integer(
        &self,
        table: &Table,
        name: &str,
        key: &str,
        range: (i64, i64),
        into: &mut i64,
    ) -> Result2<()> {
        if let Some(value) = self.value(table, name, key)? {
            let found = value.as_integer().filter(|found| (range.0..=range.1).contains(found));
            *into = found.ok_or_else(|| {
                self.problem(
                    value.span(),
                    format!("{name}: expected a whole number from {} to {}", range.0, range.1),
                )
            })?;
        }
        Ok(())
    }

    fn table<'t>(&self, root: &'t Table, key: &str) -> Result2<Option<&'t Table>> {
        match root.get(key) {
            None => Ok(None),
            Some(Item::Table(table)) => Ok(Some(table)),
            Some(item) => Err(self.problem(item.span(), format!("{key}: expected a [{key}] table"))),
        }
    }

    fn note_unknown(&mut self, table: &Table, prefix: &str, known: &[&str]) {
        for (key, item) in table.iter() {
            if !known.contains(&key) {
                let span = table.key(key).and_then(toml_edit::Key::span).or_else(|| item.span());
                let line = span.map_or(0, |span| line_of(self.text, span.start));
                self.unknown.push((line, format!("{prefix}{key}")));
            }
        }
    }
}

type Result2<T> = std::result::Result<T, Problem>;

/// Reads `text`. A syntax error, a value of the wrong kind or a choice that is not one of the
/// listed ones is a [`Problem`]; unknown keys are listed, not refused.
pub fn parse(text: &str) -> Result2<Parsed> {
    let document = Document::parse(text).map_err(|error| Problem {
        line: error.span().map(|span| line_of(text, span.start)),
        message: error.message().trim().to_owned(),
    })?;
    let root: &Table = document.as_table();
    let mut reader = Reader { text, unknown: Vec::new() };
    let mut settings = Settings::default();

    reader.string(root, "server_url", "server_url", &mut settings.server_url)?;
    if !settings.server_url.is_empty() {
        settings.server_url = server_origin(&settings.server_url).map_err(|message| {
            reader.problem(root.get("server_url").and_then(Item::span), format!("server_url: {message}"))
        })?;
    }
    let mut token = String::new();
    reader.string(root, "api_token", "api_token", &mut token)?;
    settings.api_token = Secret::new(token);
    let mut key = String::new();
    reader.string(root, "openai_api_key", "openai_api_key", &mut key)?;
    settings.openai_api_key = Secret::new(key);
    reader.note_unknown(
        root,
        "",
        &["server_url", "api_token", "openai_api_key", "refine", "display", "graph"],
    );

    if let Some(refine) = reader.table(root, "refine")? {
        reader.string(refine, "refine.model", "model", &mut settings.refine.model)?;
        reader.choice(refine, "refine.effort", "effort", EFFORTS, &mut settings.refine.effort)?;
        reader.note_unknown(refine, "refine.", &["model", "effort"]);
    }
    if let Some(display) = reader.table(root, "display")? {
        let display_settings = &mut settings.display;
        reader.choice(display, "display.images", "images", IMAGES, &mut display_settings.images)?;
        reader.choice(
            display,
            "display.enter_on_attachment",
            "enter_on_attachment",
            ENTER_ON_ATTACHMENT,
            &mut display_settings.enter_on_attachment,
        )?;
        let mut rows = i64::from(display_settings.inline_max_rows);
        reader.integer(display, "display.inline_max_rows", "inline_max_rows", (1, 200), &mut rows)?;
        display_settings.inline_max_rows = u16::try_from(rows).unwrap_or(24);
        reader.choice(
            display,
            "display.line_numbers",
            "line_numbers",
            LINE_NUMBERS,
            &mut display_settings.line_numbers,
        )?;
        reader.choice(display, "display.icons", "icons", ICONS, &mut display_settings.icons)?;
        reader.note_unknown(
            display,
            "display.",
            &["images", "enter_on_attachment", "inline_max_rows", "line_numbers", "icons"],
        );
    }
    if let Some(graph) = reader.table(root, "graph")? {
        reader.bool(graph, "graph.tags", "tags", &mut settings.graph.tags)?;
        reader.bool(graph, "graph.attachments", "attachments", &mut settings.graph.attachments)?;
        reader.bool(graph, "graph.orphans", "orphans", &mut settings.graph.orphans)?;
        let mut labels = i64::from(settings.graph.labels);
        reader.integer(graph, "graph.labels", "labels", (0, 2), &mut labels)?;
        settings.graph.labels = u8::try_from(labels).unwrap_or(1);
        reader.note_unknown(graph, "graph.", &["tags", "attachments", "orphans", "labels"]);
    }
    Ok(Parsed { settings, unknown: reader.unknown })
}

/// An http(s) address as its origin (`parse_server_url` in raven-net words it the same way).
pub fn server_origin(input: &str) -> std::result::Result<String, &'static str> {
    let url =
        url::Url::parse(input.trim()).map_err(|_| "enter a full address, e.g. https://api.example.com")?;
    if !matches!(url.scheme(), "http" | "https") {
        return Err("use an http:// or https:// address.");
    }
    if url.host_str().is_none_or(str::is_empty) {
        return Err("enter a full address, e.g. https://api.example.com");
    }
    Ok(url.origin().ascii_serialization())
}

/// What kind of value a settable key takes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Kind {
    Text,
    Bool,
    Integer,
}

/// Every key `raven-tui settings set` accepts, as `table.key` for the tables' ones.
pub const KEYS: &[&str] = &[
    "server_url",
    "api_token",
    "openai_api_key",
    "refine.model",
    "refine.effort",
    "display.images",
    "display.enter_on_attachment",
    "display.inline_max_rows",
    "display.line_numbers",
    "display.icons",
    "graph.tags",
    "graph.attachments",
    "graph.orphans",
    "graph.labels",
];

fn kind_of(key: &str) -> Option<Kind> {
    if !KEYS.contains(&key) {
        return None;
    }
    Some(match key {
        "graph.tags" | "graph.attachments" | "graph.orphans" => Kind::Bool,
        "display.inline_max_rows" | "graph.labels" => Kind::Integer,
        _ => Kind::Text,
    })
}

/// A key as [`KEYS`] names it: `icons` is short for `display.icons` (`raven-tui settings set
/// icons ascii`); every other key is taken as written.
pub fn canonical_key(key: &str) -> &str {
    match key {
        "icons" => "display.icons",
        other => other,
    }
}

/// The keys whose values are secrets: never echoed.
pub fn is_secret(key: &str) -> bool {
    matches!(key, "api_token" | "openai_api_key")
}

/// `text` with `key` set to `value`, every comment and every other line kept. The result is
/// parsed before it is returned, so a value that would break the file is refused.
pub fn set_in_text(text: &str, key: &str, value: &str) -> std::result::Result<String, String> {
    let key = canonical_key(key);
    let kind =
        kind_of(key).ok_or_else(|| format!("unknown setting {key:?} (one of: {})", KEYS.join(", ")))?;
    let value = value.trim();
    let mut new: Value = match kind {
        Kind::Text => Value::from(value),
        Kind::Bool => {
            Value::from(value.parse::<bool>().map_err(|_| format!("{key}: expected true or false"))?)
        }
        Kind::Integer => {
            Value::from(value.parse::<i64>().map_err(|_| format!("{key}: expected a whole number"))?)
        }
    };
    let mut document: DocumentMut = text.parse().map_err(|error: toml_edit::TomlError| {
        format!("{FILE_NAME} does not parse, so it was not changed: {}", error.message().trim())
    })?;
    let (table, name) = match key.split_once('.') {
        Some((table, name)) => {
            let item = document.entry(table).or_insert_with(toml_edit::table);
            let table =
                item.as_table_mut().ok_or_else(|| format!("{table} is not a table in {FILE_NAME}"))?;
            (table, name)
        }
        None => (document.as_table_mut(), key),
    };
    match table.get_mut(name).and_then(Item::as_value_mut) {
        Some(old) => {
            // The comment after the value belongs to the value's decoration: carried over.
            let decor = old.decor().clone();
            *new.decor_mut() = decor;
            *old = new;
        }
        None => {
            table.insert(name, Item::Value(new));
        }
    }
    let written = document.to_string();
    parse(&written).map_err(|problem| problem.to_string())?;
    Ok(written)
}

/// Creates `path` from [`TEMPLATE`] (0600) when it does not exist. `Ok(true)`: it was created.
pub fn create_if_missing(path: &Path) -> Result<bool> {
    crate::fsx::create_owner_only(path, TEMPLATE.as_bytes())
}

/// Sets one key in the file at `path` (created from the template first if missing), keeping
/// every comment; the file is replaced whole, owner-only.
pub fn set(path: &Path, key: &str, value: &str) -> std::result::Result<(), String> {
    create_if_missing(path).map_err(|error| error.to_string())?;
    let text = std::fs::read_to_string(path).map_err(|error| format!("{}: {error}", path.display()))?;
    let written = set_in_text(&text, key, value)?;
    crate::fsx::write_owner_only(path, written.as_bytes()).map_err(|error| error.to_string())
}

/// The file as the app holds it: the last good values, and what it has already warned about.
#[derive(Debug)]
pub struct SettingsFile {
    path: PathBuf,
    current: Settings,
    warned: BTreeSet<String>,
}

/// What a read of the file found.
#[derive(Debug, Default)]
pub struct Loaded {
    /// The values in force changed.
    pub changed: bool,
    /// Lines for the command row: a tightened mode, the problem, unknown keys (once each).
    pub notices: Vec<String>,
    /// The file did not parse; the values in force are the last good ones.
    pub problem: Option<Problem>,
}

impl SettingsFile {
    /// Creates the file from the template if it is missing, then reads it.
    pub fn open(path: &Path) -> Result<(Self, Loaded)> {
        create_if_missing(path)?;
        let mut file =
            Self { path: path.to_path_buf(), current: Settings::default(), warned: BTreeSet::new() };
        let loaded = file.reload()?;
        Ok((file, loaded))
    }

    /// Values that live only in memory (tests).
    pub fn in_memory(settings: Settings) -> Self {
        Self { path: PathBuf::new(), current: settings, warned: BTreeSet::new() }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn current(&self) -> &Settings {
        &self.current
    }

    /// Reads the file again. A file that does not parse leaves the values in force alone.
    pub fn reload(&mut self) -> Result<Loaded> {
        let mut loaded = Loaded::default();
        if self.path.as_os_str().is_empty() {
            return Ok(loaded);
        }
        let text = match std::fs::read_to_string(&self.path) {
            Ok(text) => text,
            // Deleted while raven runs: the values in force stay, and the next launch makes a new one.
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                loaded.notices.push(format!("{FILE_NAME} is gone; the last settings stay in force"));
                return Ok(loaded);
            }
            Err(error) => return Err(io_error(&self.path)(error)),
        };
        // It holds two secrets: someone who widened it gets it narrowed again, and is told.
        if crate::fsx::tighten(&self.path, false).map_err(io_error(&self.path))? {
            loaded.notices.push(format!("{FILE_NAME} was readable by others; it is owner-only (0600) again"));
        }
        match parse(&text) {
            Ok(parsed) => {
                for (line, key) in parsed.unknown {
                    if self.warned.insert(key.clone()) {
                        loaded.notices.push(format!("{FILE_NAME}:{line}: unknown setting {key} (ignored)"));
                    }
                }
                loaded.changed = parsed.settings != self.current;
                self.current = parsed.settings;
            }
            Err(problem) => {
                loaded.notices.push(problem.to_string());
                loaded.problem = Some(problem);
            }
        }
        Ok(loaded)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_template_parses_to_the_defaults_and_has_every_key() {
        let parsed = parse(TEMPLATE).expect("the template parses");
        assert_eq!(parsed.settings, Settings::default());
        assert!(parsed.unknown.is_empty());
        for key in KEYS {
            let name = key.rsplit('.').next().expect("a name");
            assert!(TEMPLATE.contains(&format!("\n{name} = ")), "{key} is not in the template");
        }
    }

    #[test]
    fn values_are_read_and_secrets_stay_secret() {
        let text = TEMPLATE
            .replace("server_url = \"\"", "server_url = \"http://127.0.0.1:9/some/path\"")
            .replace("api_token = \"\"", "api_token = \" tok-123 \"")
            .replace("labels = 1", "labels = 2")
            .replace("images = \"auto\"", "images = \"blocks\"");
        let settings = parse(&text).expect("parses").settings;
        assert_eq!(settings.server_url, "http://127.0.0.1:9", "kept as an origin");
        assert_eq!(settings.api_token.expose(), "tok-123", "trimmed");
        assert_eq!(settings.graph.labels, 2);
        assert_eq!(settings.display.images, "blocks");
        assert!(!format!("{settings:?}").contains("tok-123"), "Debug never prints a secret");
    }

    #[test]
    fn a_problem_names_its_line() {
        let wrong_kind = TEMPLATE.replace("server_url = \"\"", "server_url = 5");
        assert_eq!(
            parse(&wrong_kind).expect_err("refused").to_string(),
            "settings.toml:2: server_url: expected a string"
        );
        let broken = TEMPLATE.replace("model = \"gpt-6-luna\"", "model = gpt-6-luna");
        let problem = parse(&broken).expect_err("refused");
        assert_eq!(problem.line, Some(7), "{problem}");
        let choice = TEMPLATE.replace("effort = \"low\"", "effort = \"max\"");
        assert_eq!(
            parse(&choice).expect_err("refused").to_string(),
            "settings.toml:8: refine.effort: expected one of none | low | medium | high"
        );
        let range = TEMPLATE.replace("labels = 1", "labels = 7");
        assert_eq!(
            parse(&range).expect_err("refused").to_string(),
            "settings.toml:21: graph.labels: expected a whole number from 0 to 2"
        );
        let url = TEMPLATE.replace("server_url = \"\"", "server_url = \"ftp://x\"");
        assert_eq!(
            parse(&url).expect_err("refused").to_string(),
            "settings.toml:2: server_url: use an http:// or https:// address."
        );
    }

    #[test]
    fn unknown_keys_are_listed_with_their_line() {
        let text = format!("{TEMPLATE}colour = \"red\"\n").replace("[display]\n", "[display]\nfont = 3\n");
        let parsed = parse(&text).expect("parses");
        assert_eq!(parsed.unknown, [(11, "display.font".to_owned()), (23, "graph.colour".to_owned())]);
    }

    #[test]
    fn set_edits_one_line_and_keeps_every_comment() {
        let written = set_in_text(TEMPLATE, "openai_api_key", "sk-test-1").expect("sets");
        let expected = TEMPLATE.replace("openai_api_key = \"\"", "openai_api_key = \"sk-test-1\"");
        assert_eq!(written, expected);
        let written = set_in_text(&written, "graph.tags", "false").expect("sets");
        assert!(written.contains("tags = false\n"));
        let written = set_in_text(&written, "display.inline_max_rows", "12").expect("sets");
        assert!(written.contains("inline_max_rows = 12\n"));
        assert_eq!(written.lines().count(), TEMPLATE.lines().count());
        assert!(set_in_text(&written, "refine.effort", "max").is_err(), "a value that would break the file");
        assert!(set_in_text(&written, "nope", "x").expect_err("refused").contains("unknown setting"));
        assert!(set_in_text(&written, "graph.tags", "yes").is_err());
        // A key missing from the file is added, in its table.
        let without = TEMPLATE.replace("line_numbers = \"off\"       # off | absolute | relative\n", "");
        let added = set_in_text(&without, "display.line_numbers", "relative").expect("adds");
        assert_eq!(parse(&added).expect("parses").settings.display.line_numbers, "relative");
    }

    #[test]
    fn icons_are_nerd_or_ascii_and_set_by_their_short_name() {
        assert_eq!(parse(TEMPLATE).expect("parses").settings.display.icons, "nerd");
        // The owner's file from before the key existed: the default.
        let without = TEMPLATE.replace(
            "icons = \"nerd\"             # nerd (Nerd Font symbols) | ascii (no symbol font needed)\n",
            "",
        );
        assert!(!without.contains("icons"));
        assert_eq!(parse(&without).expect("parses").settings.display.icons, "nerd");
        let added = set_in_text(&without, "icons", "ascii").expect("adds");
        assert!(added.contains("[display]") && added.contains("icons = \"ascii\""), "{added}");
        assert_eq!(parse(&added).expect("parses").settings.display.icons, "ascii");
        let kept = set_in_text(TEMPLATE, "display.icons", "ascii").expect("sets");
        assert!(kept.contains("icons = \"ascii\"             # nerd (Nerd Font symbols)"), "{kept}");
        assert!(set_in_text(TEMPLATE, "icons", "emoji").expect_err("refused").contains("nerd | ascii"));
    }

    #[cfg(unix)]
    #[test]
    fn the_file_keeps_the_last_good_values_and_is_tightened() {
        use std::os::unix::fs::PermissionsExt as _;
        let dir = tempfile::tempdir().expect("temp dir");
        let path = dir.path().join("settings.toml");
        let (mut file, loaded) = SettingsFile::open(&path).expect("opens");
        assert_eq!(std::fs::read_to_string(&path).expect("reads"), TEMPLATE);
        assert_eq!(crate::fsx::mode(&path), Some(0o600));
        assert!(loaded.notices.is_empty(), "{:?}", loaded.notices);

        set(&path, "api_token", "good").expect("sets");
        assert!(file.reload().expect("reads").changed);
        assert_eq!(file.current().api_token.expose(), "good");

        std::fs::write(&path, TEMPLATE.replace("api_token = \"\"", "api_token = \"unterminated"))
            .expect("breaks it");
        let loaded = file.reload().expect("reads");
        assert!(!loaded.changed);
        assert_eq!(loaded.problem.as_ref().and_then(|problem| problem.line), Some(3));
        assert_eq!(file.current().api_token.expose(), "good", "the last good values stay");

        std::fs::write(&path, format!("{TEMPLATE}odd = 1\n")).expect("fixes it");
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).expect("chmod");
        let loaded = file.reload().expect("reads");
        assert!(loaded.changed, "back to the file's values");
        assert_eq!(
            loaded.notices,
            [
                "settings.toml was readable by others; it is owner-only (0600) again".to_owned(),
                "settings.toml:22: unknown setting graph.odd (ignored)".to_owned(),
            ]
        );
        assert_eq!(crate::fsx::mode(&path), Some(0o600));
        assert!(file.reload().expect("reads").notices.is_empty(), "each unknown key is warned about once");
    }

    #[test]
    fn a_broken_file_at_launch_gives_the_defaults() {
        let dir = tempfile::tempdir().expect("temp dir");
        let path = dir.path().join("settings.toml");
        std::fs::write(&path, "server_url = \"http://127.0.0.1:1\"\napi_token = 7\n").expect("writes");
        let (file, loaded) = SettingsFile::open(&path).expect("opens");
        assert_eq!(file.current(), &Settings::default());
        assert_eq!(
            loaded.notices.last().map(String::as_str),
            Some("settings.toml:2: api_token: expected a string")
        );
        assert!(std::fs::read_to_string(&path).expect("reads").contains("api_token = 7"), "never rewritten");
    }
}
