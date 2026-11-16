//! Attachments and images (phase 8, M1–M11): attaching files, the reuse picker,
//! pictures in the note, embed sizes, the viewer and the PDF text reader.
//!
//! - [`worker`]: the files thread — imports, decoding, scaling, PDF text, saving, the clipboard.
//! - [`probe`]: which graphics the terminal has, asked after the first frame.
//! - [`embed`]: an embed in the note: the rows it takes and what is painted on them.
//! - [`dialog`]: the path prompts, the rename dialog, the reuse picker, the actions list.
//! - [`viewer`]: the attachment viewer page (v2 §1.5) — a picture, a PDF's pages as pictures
//!   (or its text layer), a video's card.
//! - [`encode`]: pixels into the terminal's protocol (kitty, iTerm2, sixel, half-blocks), with
//!   tmux passthrough.
//!
//! Quick Look (v2 §3, D7): `Space` on an embed, in the viewer and on an hnote shows the file in
//! `qlmanage -p`; `Space`, `Esc` or `q` close it again. `Enter` on an attachment opens the viewer
//! where pictures are real pixels and Quick Look where they would be half-blocks (Apple
//! Terminal, tmux without passthrough); `[display] enter_on_attachment` decides otherwise.
//!
//! The UI thread never reads a file: `update` returns [`FilesRequest`]s, drawing notes down
//! what it lacked ([`State::want`]) and the runtime sends that after the frame.

pub mod dialog;
pub mod embed;
pub mod encode;
pub mod ink;
pub mod probe;
pub mod viewer;
pub mod worker;

use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::Arc;

use raven_core::attachments::{
    Embed, Kind, Position, attachment_id, attachment_kind, attachment_markdown, attachment_position,
    embeds_in, stable_file_url,
};
use raven_core::editor::{Action, Mode, Selection};
use raven_store::FileAsset;
use serde_json::Value;

use crate::app::App;
use crate::event::{Command, SyncEvent, SyncRequest};
use crate::screens::note::Open;
use crate::screens::{ATTACH_DIALOG, NOTE, ScreenId};
use crate::shell::toast;
use probe::{ImagesMode, Probe};
use worker::{FilesEvent, FilesRequest, Graphics, Info, Picture, PictureKey, source_key};

/// `importFiles` in `NoteScreen.svelte`.
pub const IMPORT_FAILED: &str = "could not import: ";
pub const IMPORT_RETRY: &str = ". use attach files to retry.";
pub const RENAME_FAILED: &str = "could not rename attachment.";
pub const IMAGE_COPIED: &str = "image copied";
pub const NOT_AN_IMAGE: &str = "only a picture can be copied";
pub const NO_EMBED: &str = "put the caret on an attachment first";
pub const READING: &str = "leave reading view to change the note";
/// Pictures kept at once; past this the cache is emptied and what is on screen is asked again.
const PICTURES_KEPT: usize = 48;

/// What the runtime found at launch.
#[derive(Clone, Debug, Default)]
pub struct Setup {
    pub mode: ImagesMode,
    /// What this terminal answered in an earlier run, or what the mode forces.
    pub probe: Option<Probe>,
    /// The terminal's name in the cache.
    pub terminal: String,
    /// `twozero.tui.graphics` as saved.
    pub cache: Option<Value>,
    /// Where "save as" offers to put a file.
    pub save_dir: String,
    /// `RAVEN_TUI_TEXT_SIZING`: sized headings on or off whatever the terminal answered.
    pub text_sizing: Option<bool>,
}

pub struct State {
    /// The file rows, as the store last listed them.
    pub files: Arc<Vec<FileAsset>>,
    listed: bool,
    pub mode: ImagesMode,
    pub graphics: Graphics,
    /// A cell in pixels.
    pub cell: (u16, u16),
    pub terminal: String,
    cache: Option<Value>,
    /// The terminal sizes text (OSC 66): headings are drawn larger (`crate::headings`).
    pub text_sizing: bool,
    /// What `RAVEN_TUI_TEXT_SIZING` forces, if anything.
    text_sizing_forced: Option<bool>,
    /// What is known of each source, or why it cannot be shown.
    pub info: HashMap<Arc<str>, Result<Info, String>>,
    asked_info: HashSet<Arc<str>>,
    pub pictures: HashMap<PictureKey, Result<Picture, String>>,
    asked_pictures: HashSet<PictureKey>,
    /// What drawing lacked; the runtime sends it after the frame ([`State::take_wanted`]).
    wanted: Vec<FilesRequest>,
    /// What the editors ask for an embed's rows.
    pub sizer: Rc<embed::Sizer>,
    pub dialog: Option<dialog::Dialog>,
    /// Where the keyboard goes when the dialog closes.
    pub dialog_return: ScreenId,
    pub viewer: Option<viewer::Viewer>,
    /// The page each PDF embed shows in the note.
    pub pdf_pages: HashMap<Arc<str>, u32>,
    /// The folder the next "attach files…" and "save as" start in.
    pub attach_dir: String,
    pub save_dir: String,
    /// The last "save as", to ask again when a file is already at its path.
    pub last_save: Option<(Arc<str>, String)>,
    /// Inside tmux with passthrough on (`probe.rs`): escapes are wrapped for it.
    pub tmux: bool,
    /// `[display] enter_on_attachment`: `auto`, `viewer` or `quicklook` (D7).
    pub enter_on_attachment: String,
    /// The Quick Look window this app opened is (as far as it knows) open.
    pub quick_look_open: bool,
    /// The PDF page the viewer last told the files thread it shows (for the pages ahead).
    ahead: Option<PictureKey>,
}

impl Default for State {
    fn default() -> Self {
        let probe = Probe::default();
        Self {
            files: Arc::default(),
            listed: false,
            mode: ImagesMode::Auto,
            graphics: probe.graphics,
            cell: probe.cell,
            terminal: String::new(),
            cache: None,
            text_sizing: false,
            text_sizing_forced: None,
            info: HashMap::new(),
            asked_info: HashSet::new(),
            pictures: HashMap::new(),
            asked_pictures: HashSet::new(),
            wanted: Vec::new(),
            sizer: Rc::new(embed::Sizer::new(probe.graphics, probe.cell)),
            dialog: None,
            dialog_return: NOTE,
            viewer: None,
            pdf_pages: HashMap::new(),
            attach_dir: "~/".to_owned(),
            save_dir: "~".to_owned(),
            last_save: None,
            tmux: false,
            enter_on_attachment: "auto".to_owned(),
            quick_look_open: false,
            ahead: None,
        }
    }
}

impl State {
    /// The key of a whole picture fitted into `cols × rows` cells, drawn this terminal's way.
    pub fn key(&self, src: Arc<str>, cols: u16, rows: u16) -> PictureKey {
        PictureKey { tmux: self.tmux, ..PictureKey::boxed(src, cols, rows, self.graphics, self.cell) }
    }

    /// D7: `Enter` on an attachment opens Quick Look instead of the viewer.
    pub fn enter_opens_quick_look(&self) -> bool {
        match self.enter_on_attachment.as_str() {
            "quicklook" => true,
            "viewer" => false,
            // Real pixels: the viewer. Half-blocks: Quick Look shows the file better, on a Mac.
            _ => cfg!(target_os = "macos") && !self.graphics.pixels() && self.graphics != Graphics::Off,
        }
    }

    /// What is known of a source; asks the files thread the first time.
    pub fn info_of(&mut self, src: &Arc<str>) -> Option<&Result<Info, String>> {
        if !self.info.contains_key(src) && self.asked_info.insert(src.clone()) {
            self.wanted.push(FilesRequest::Inspect { src: src.clone() });
        }
        self.info.get(src)
    }

    /// The picture for a key; asks the files thread the first time.
    pub fn picture_of(&mut self, key: &PictureKey) -> Option<&Result<Picture, String>> {
        if !self.pictures.contains_key(key) && self.asked_pictures.insert(key.clone()) {
            self.wanted.push(FilesRequest::Picture(key.clone()));
        }
        self.pictures.get(key)
    }

    /// The viewer shows PDF page `key`: once per page, the files thread gets the pages either
    /// side ready (`worker::idle`) — whether this one came from it just now or was ready.
    pub fn shown_page(&mut self, key: &PictureKey) {
        if key.page > 0 && self.ahead.as_ref() != Some(key) {
            self.ahead = Some(key.clone());
            if self.pictures.contains_key(key) {
                self.wanted.push(FilesRequest::Ahead(key.clone()));
            }
        }
    }

    /// What the last frames lacked. The runtime sends these to the files thread.
    pub fn take_wanted(&mut self) -> Vec<FilesRequest> {
        std::mem::take(&mut self.wanted)
    }

    /// The files the catalog and the picker list: the kinds the app shows, by name.
    pub fn listed_files(&self, query: &str) -> Vec<&FileAsset> {
        let query = query.to_lowercase();
        let mut files: Vec<&FileAsset> = self
            .files
            .iter()
            .filter(|file| {
                attachment_kind(&file.mime_type, &file.name).is_some()
                    && file.name.to_lowercase().contains(&query)
            })
            .collect();
        files.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()).then_with(|| a.id.cmp(&b.id)));
        files
    }

    pub fn file(&self, id: &str) -> Option<&FileAsset> {
        self.files.iter().find(|file| file.id == id)
    }

    /// Forgets every answer that said "cannot be shown", so it is asked again.
    fn forget_failures(&mut self) {
        self.info.retain(|_, info| info.is_ok());
        self.pictures.retain(|_, picture| picture.is_ok());
        let (info, pictures) = (&self.info, &self.pictures);
        self.asked_info.retain(|src| info.contains_key(src));
        self.asked_pictures.retain(|key| pictures.contains_key(key));
    }

    fn set_graphics(&mut self, graphics: Graphics, cell: (u16, u16)) {
        self.graphics = graphics;
        self.cell = cell;
        self.sizer.set_graphics(graphics, cell);
        self.pictures.clear();
        self.asked_pictures.clear();
    }
}

/// The kind of a file row.
pub fn kind_of(file: &FileAsset) -> Kind {
    attachment_kind(&file.mime_type, &file.name).unwrap_or(Kind::Image)
}

/// Applies what the runtime found at launch.
pub fn start(app: &mut App, setup: Setup) {
    let probe = match setup.mode {
        ImagesMode::Force(graphics) => {
            Probe { cell: setup.probe.map_or(probe::DEFAULT_CELL, |probe| probe.cell), ..Probe::default() }
                .with(graphics)
        }
        ImagesMode::Auto => setup.probe.unwrap_or_default(),
    };
    let attach = &mut app.attach;
    attach.mode = setup.mode;
    attach.terminal = setup.terminal;
    attach.cache = setup.cache;
    attach.set_graphics(probe.graphics, probe.cell);
    attach.text_sizing_forced = setup.text_sizing;
    attach.text_sizing =
        setup.text_sizing.unwrap_or_else(|| setup.probe.is_some_and(|probe| probe.text_sizing));
    if !setup.save_dir.is_empty() {
        attach.save_dir = setup.save_dir;
    }
}

/// Every editor on screen: the editor page's note.
fn editors(app: &mut App) -> impl Iterator<Item = &mut Open> {
    app.note.iter_mut()
}

fn relayout(app: &mut App) {
    for open in editors(app) {
        open.editor.embeds_changed();
    }
    app.request_draw();
}

/// The end of every `App::update`.
pub fn after_update(app: &mut App, commands: &mut Vec<Command>) {
    // The file rows are read once the store has answered (so the database exists).
    if app.loaded && !app.attach.listed {
        app.attach.listed = true;
        commands.push(Command::Files(FilesRequest::List));
    }
    let sizer = app.attach.sizer.clone();
    for open in editors(app) {
        if !open.embeds {
            open.embeds = true;
            let sizer = sizer.clone();
            open.editor.set_embed_rows(Some(Rc::new(move |line: &str, width: u16| sizer.rows(line, width))));
        }
    }
    // An embed is never taller than the pane that shows it.
    if app.note.is_some() {
        let text = crate::screens::note::areas(app.layout().note, crate::screens::note::chrome(app)).text;
        if text.height > 0 && app.attach.sizer.set_text_rows(text.height) {
            relayout(app);
        }
    }
    // A dialog has the keyboard or it is closed; the viewer covers the terminal or it is closed.
    if app.attach.dialog.is_some() && app.focus != ATTACH_DIALOG {
        app.attach.dialog = None;
        app.request_draw();
    }
    if app.attach.viewer.is_some() && !crate::shell::viewer_open(app) {
        app.attach.viewer = None;
        app.request_draw();
    }
    // Leaving the app closes the Quick Look window it opened (the runtime makes sure of it too).
    if app.quitting && app.attach.quick_look_open {
        app.attach.quick_look_open = false;
        let at = commands.iter().position(|command| *command == Command::Quit).unwrap_or(commands.len());
        commands.insert(at, Command::Files(FilesRequest::CloseQuickLook));
    }
    if app.attach.pictures.len() > PICTURES_KEPT {
        app.attach.pictures.clear();
        app.attach.asked_pictures.clear();
        app.request_draw();
    }
}

/// Sync told the app something: after a run the blobs it fetched can be shown, and the file
/// rows may have changed.
pub fn on_sync(app: &mut App, event: &SyncEvent) -> Vec<Command> {
    match event {
        SyncEvent::RemoteChanged | SyncEvent::Finished => {
            app.attach.forget_failures();
            let sizer = app.attach.sizer.clone();
            sizer.forget_failures();
            relayout(app);
            vec![Command::Files(FilesRequest::List)]
        }
        _ => Vec::new(),
    }
}

/// The server the stable address of a new attachment is written with.
fn base(app: &App) -> String {
    app.sync.server.clone()
}

/// Whether the open note can be changed, with why not said once.
fn editable(app: &mut App) -> Option<String> {
    let open = app.note.as_ref()?;
    if open.editor.mode() == Mode::Reading {
        toast::info(app, READING);
        return None;
    }
    Some(open.id.clone())
}

/// Puts markdown into the open note at the caret.
fn insert(app: &mut App, note: &str, text: String) -> Vec<Command> {
    if app.note.as_ref().is_none_or(|open| open.id != note) {
        toast::info(app, "the note was closed: reuse the attachment from the note menu");
        return Vec::new();
    }
    app.edit(Action::Paste(text))
}

/// What became of a request to the files thread.
pub fn on_event(app: &mut App, event: FilesEvent) -> Vec<Command> {
    match event {
        FilesEvent::Files(files) => {
            app.attach.files = files;
        }
        FilesEvent::Attached { note, markdown, failed } => {
            let mut commands = Vec::new();
            if !markdown.is_empty() {
                // `editor.insert('\n' + imported.join('\n\n') + '\n')`.
                commands = insert(app, &note, format!("\n{}\n", markdown.join("\n\n")));
                // The rows and the bytes go up with the next push.
                app.sync.local_write(app.now);
            }
            if !failed.is_empty() {
                toast::error(app, &format!("{IMPORT_FAILED}{}{IMPORT_RETRY}", failed.join(", ")));
            }
            return commands;
        }
        FilesEvent::NotFiles { note, text } => return insert(app, &note, text),
        FilesEvent::Renamed(renamed) => match renamed {
            Ok(_) => {
                if matches!(app.attach.dialog, Some(dialog::Dialog::Rename { .. })) {
                    dialog::close(app);
                }
                app.sync.local_write(app.now);
            }
            Err(why) => match &mut app.attach.dialog {
                Some(dialog::Dialog::Rename { error, .. }) => *error = Some(why),
                _ => toast::error(app, &format!("{RENAME_FAILED} {why}")),
            },
        },
        FilesEvent::Deleted(deleted) => match deleted {
            Ok(name) => {
                toast::info(app, &format!("deleted {name}"));
                app.sync.local_write(app.now);
            }
            Err(why) => toast::error(app, &format!("could not delete the attachment: {why}")),
        },
        FilesEvent::Info { src, info } => {
            app.attach.sizer.learn(&src, &info);
            app.attach.info.insert(src.clone(), info);
            relayout(app);
            viewer::info_arrived(app, &src);
        }
        FilesEvent::Picture { key, picture } => {
            app.attach.pictures.insert(key, picture);
        }
        FilesEvent::Saved(saved) => match saved {
            Ok(path) => toast::success(app, &format!("saved to {path}")),
            Err(worker::SaveError::Exists(typed)) => dialog::ask_replace(app, &typed),
            Err(worker::SaveError::Failed(why)) => toast::error(app, &format!("could not save: {why}")),
        },
        FilesEvent::CopiedImage(copied) => match copied {
            Ok(_) => toast::success(app, IMAGE_COPIED),
            Err(why) => toast::error(app, &why),
        },
        FilesEvent::Opened(opened) => {
            if let Err(why) = opened {
                toast::error(app, &why);
            }
        }
        FilesEvent::QuickLook(shown) => match shown {
            Ok(open) => app.attach.quick_look_open = open,
            Err(why) => {
                app.attach.quick_look_open = false;
                toast::error(app, &why);
            }
        },
        FilesEvent::Completed { typed, completed, candidates } => {
            dialog::completed(app, &typed, completed, candidates)
        }
        FilesEvent::Probed(probe) => {
            let cache = probe::with_cached(app.attach.cache.as_ref(), &app.attach.terminal, probe);
            app.attach.cache = Some(cache.clone());
            if app.attach.mode == ImagesMode::Auto {
                app.attach.set_graphics(probe.graphics, probe.cell);
                relayout(app);
            }
            if app.attach.text_sizing_forced.is_none() {
                app.attach.text_sizing = probe.text_sizing;
            }
            // The text-sizing question drew on the screen: everything is drawn again.
            app.clear_screen = true;
            app.request_draw();
            return vec![Command::SaveSetting { key: probe::CACHE_KEY, value: cache }];
        }
        FilesEvent::Failed(why) => toast::error(app, &why),
    }
    Vec::new()
}

// --- the embed under the caret ---------------------------------------------------------------

/// An embed of the line the caret is on.
pub struct AtCaret {
    /// Where the line starts, in characters of the note.
    pub line_start: usize,
    pub text: String,
    pub embed: Embed,
}

/// The text of a line of the note, without its line break.
pub fn line_text(open: &Open, line: usize) -> String {
    let rope = open.editor.rope();
    if line >= rope.len_lines() {
        return String::new();
    }
    let text = rope.line(line).to_string();
    text.trim_end_matches(['\n', '\r']).to_owned()
}

fn caret_line(open: &Open) -> (usize, usize, String) {
    let rope = open.editor.rope();
    let line = rope.char_to_line(open.editor.selection().head.min(rope.len_chars()));
    (line, rope.line_to_char(line), line_text(open, line))
}

pub fn embed_at_caret(open: &Open) -> Option<AtCaret> {
    let (_, line_start, text) = caret_line(open);
    let embed = embeds_in(&text).into_iter().next()?;
    Some(AtCaret { line_start, text, embed })
}

/// The links to attachments on a line that are not its embeds: `(address, label)`. Both forms
/// are found: `[[file:id#page=2|label]]`, which is what "copy link" writes, and a markdown
/// link to a file's address.
pub fn file_links(line: &str) -> Vec<(String, String)> {
    let embeds = embeds_in(line);
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(offset) = line[at..].find("[[file:") {
        let open = at + offset;
        let Some(length) = line[open + 2..].find("]]") else { break };
        let inner = &line[open + 2..open + 2 + length];
        let (target, label) = inner.split_once('|').unwrap_or((inner, ""));
        // `![[file:id]]` is an embed, not a link.
        if !line[..open].ends_with('!') && attachment_id(target).is_some() {
            found.push((target.to_owned(), label.to_owned()));
        }
        at = open + 2 + length;
    }
    let mut at = 0;
    while let Some(offset) = line[at..].find("](") {
        let open = at + offset;
        let Some(length) = line[open + 2..].find(')') else { break };
        let address = line[open + 2..open + 2 + length].split_whitespace().next().unwrap_or_default();
        let label = line[..open].rfind('[').map_or("", |from| &line[from + 1..open]);
        let embedded = embeds.iter().any(|embed| embed.start < open && open < embed.end);
        if !embedded && attachment_id(address).is_some() {
            found.push((address.to_owned(), label.to_owned()));
        }
        at = open + 2 + length;
    }
    found
}

/// Opens what a line holds: its embed, or its first link to an attachment (at the page and
/// selection the link names).
pub fn open_line(app: &mut App, text: &str) -> Option<Vec<Command>> {
    if let Some(embed) = embeds_in(text).into_iter().next() {
        let src = source_key(&embed.src);
        let page = app.attach.pdf_pages.get(&src).copied();
        let position = match embed.kind() {
            Kind::Pdf => Some(page.map_or_else(|| attachment_position(&embed.src), Position::page)),
            _ => None,
        };
        let (kind, name) = match worker::file_of(&src).and_then(|id| app.attach.file(id)) {
            Some(file) => (kind_of(file), file.name.clone()),
            None => (embed.kind(), embed.name()),
        };
        return Some(viewer::open(app, src, name, kind, position));
    }
    let (address, label) = file_links(text).into_iter().next()?;
    let src = source_key(&address);
    let file = worker::file_of(&src).and_then(|id| app.attach.file(id));
    let (kind, name) = file.map_or((Kind::Pdf, label), |file| (kind_of(file), file.name.clone()));
    Some(viewer::open(app, src, name, kind, Some(attachment_position(&address))))
}

/// The name an embed is shown by: its file's name, else what its markdown says.
pub fn embed_name(attach: &State, embed: &Embed) -> String {
    let src = source_key(&embed.src);
    worker::file_of(&src)
        .and_then(|id| attach.file(id))
        .map_or_else(|| embed.name(), |file| file.name.clone())
}

/// The source an editor line opens: its embed, else its first link to an attachment.
fn line_source(text: &str) -> Option<Arc<str>> {
    if let Some(embed) = embeds_in(text).into_iter().next() {
        return Some(source_key(&embed.src));
    }
    file_links(text).into_iter().next().map(|(address, _)| source_key(&address))
}

/// The seam for the editor page (V5): `Enter` (or a click) on a line with an embed or a link to
/// an attachment opens it — in the viewer, or in Quick Look where pictures would be half-blocks
/// (D7). `None`: the line has neither, and the key is the editor's.
pub fn enter_line(app: &mut App, text: &str) -> Option<Vec<Command>> {
    let src = line_source(text)?;
    if app.attach.enter_opens_quick_look() {
        return Some(quick_look(app, vec![src]));
    }
    open_line(app, text)
}

/// The seam for the editor page (V5): `Space` on a line with an embed or a link to an
/// attachment shows it in Quick Look, or closes the Quick Look window that is open. `None`: the
/// line has neither.
pub fn quick_look_line(app: &mut App, text: &str) -> Option<Vec<Command>> {
    if app.attach.quick_look_open {
        return Some(close_quick_look(app));
    }
    let src = line_source(text)?;
    Some(quick_look(app, vec![src]))
}

/// Shows `srcs` in one Quick Look window (closing one this app has open).
pub fn quick_look(app: &mut App, srcs: Vec<Arc<str>>) -> Vec<Command> {
    if srcs.is_empty() {
        return Vec::new();
    }
    app.attach.quick_look_open = true;
    vec![Command::Files(FilesRequest::QuickLook { srcs })]
}

/// Closes the Quick Look window this app opened. Nothing when none is open.
pub fn close_quick_look(app: &mut App) -> Vec<Command> {
    if !std::mem::take(&mut app.attach.quick_look_open) {
        return Vec::new();
    }
    vec![Command::Files(FilesRequest::CloseQuickLook)]
}

/// `[display]` of settings.toml: `enter_on_attachment` and `inline_max_rows` (at launch and on
/// every reload).
pub fn apply_display(app: &mut App, display: &raven_store::settings::Display) {
    app.attach.enter_on_attachment.clone_from(&display.enter_on_attachment);
    if app.attach.sizer.set_cap(display.inline_max_rows) {
        relayout(app);
    }
}

/// Inside tmux with `allow-passthrough` on, pictures are sent through it (`probe.rs`).
pub fn set_passthrough(app: &mut App, on: bool) {
    if app.attach.tmux != on {
        app.attach.tmux = on;
        app.attach.pictures.clear();
        app.attach.asked_pictures.clear();
        app.request_draw();
    }
}

/// `Alt-Space` / `attachment.quick_look`: Quick Look on the embed of the caret's line.
pub fn quick_look_at_caret(app: &mut App) -> Vec<Command> {
    let Some(open) = &app.note else { return Vec::new() };
    let (_, _, text) = caret_line(open);
    match quick_look_line(app, &text) {
        Some(commands) => commands,
        None => {
            toast::info(app, NO_EMBED);
            Vec::new()
        }
    }
}

// --- commands --------------------------------------------------------------------------------

/// "attach files…" (M1): the path prompt that stands in for the file dialog.
pub fn attach(app: &mut App) -> Vec<Command> {
    let Some(note) = editable(app) else { return Vec::new() };
    let path = app.attach.attach_dir.clone();
    dialog::open(app, dialog::Dialog::Attach { note, path, hints: Vec::new() });
    Vec::new()
}

/// "reuse attachment…" (M3).
pub fn reuse(app: &mut App) -> Vec<Command> {
    let Some(note) = editable(app) else { return Vec::new() };
    dialog::open(app, dialog::Dialog::Picker { note, query: String::new(), selected: 0 });
    Vec::new()
}

/// "paste image" (M2): the picture on the system clipboard becomes an attachment.
pub fn paste_image(app: &mut App) -> Vec<Command> {
    let Some(note) = editable(app) else { return Vec::new() };
    vec![Command::Files(FilesRequest::AttachClipboard { note, base: base(app) })]
}

/// A paste into the note that is nothing but paths of attachable files (a file dropped on the
/// terminal) attaches them. `None`: an ordinary paste.
pub fn paste(app: &mut App, text: &str) -> Option<Vec<Command>> {
    if app.focus != NOTE || crate::shell::viewer_open(app) {
        return None;
    }
    let open = app.note.as_ref().filter(|open| open.editor.mode() != Mode::Reading)?;
    let paths = worker::pasted_paths(text)?;
    let request =
        FilesRequest::Attach { note: open.id.clone(), paths, base: base(app), pasted: Some(text.to_owned()) };
    Some(vec![Command::Files(request)])
}

/// The picker's choice goes into the note: `'\n' + attachmentMarkdown(file) + '\n'`.
pub fn insert_file(app: &mut App, note: &str, id: &str) -> Vec<Command> {
    let Some(file) = app.attach.file(id) else { return Vec::new() };
    let markdown = attachment_markdown(&file.name, &stable_file_url(&base(app), &file.id), &file.mime_type);
    insert(app, note, format!("\n{markdown}\n"))
}

/// Alt-o, a click: opens the embed or the attachment link of the caret's line.
pub fn open_at_caret(app: &mut App) -> Vec<Command> {
    let Some(open) = &app.note else { return Vec::new() };
    let (_, _, text) = caret_line(open);
    match open_line(app, &text) {
        Some(commands) => commands,
        None => {
            toast::info(app, NO_EMBED);
            Vec::new()
        }
    }
}

/// M6: makes the embed of the caret's line wider or narrower and writes the width into its
/// markdown, `![alt|W](…)`, as dragging its handle does on the desktop.
pub fn resize(app: &mut App, wider: bool) -> Vec<Command> {
    if editable(app).is_none() {
        return Vec::new();
    }
    let columns =
        crate::screens::note::areas(app.layout().note, crate::screens::note::chrome(app)).text.width;
    let cell = u32::from(app.attach.cell.0.max(1));
    let Some(at) = app.note.as_ref().and_then(embed_at_caret) else {
        toast::info(app, NO_EMBED);
        return Vec::new();
    };
    let Some((width, height)) = embed::resized(&at.embed, wider, u32::from(columns) * cell, cell) else {
        return Vec::new();
    };
    let old = &at.text[at.embed.start..at.embed.end];
    let new = raven_core::attachments::with_embed_size(old, Some(width), height);
    if new == old {
        return Vec::new();
    }
    let start = at.line_start + at.text[..at.embed.start].chars().count();
    let end = start + old.chars().count();
    if let Some(open) = &mut app.note {
        open.editor.set_selection(Selection { anchor: start, head: end });
    }
    let commands = app.edit(Action::Paste(new));
    // The caret goes back to the start of the embed, so the next step finds it again and a
    // long address (a `data:` picture) does not scroll the picture away.
    if let Some(open) = &mut app.note {
        open.editor.set_selection(Selection::caret(start));
    }
    commands
}

/// The PDF embed of the caret's line turns its page.
pub fn embed_page(app: &mut App, by: i32) -> Vec<Command> {
    let Some(at) = app.note.as_ref().and_then(embed_at_caret).filter(|at| at.embed.kind() == Kind::Pdf)
    else {
        toast::info(app, NO_EMBED);
        return Vec::new();
    };
    let src = source_key(&at.embed.src);
    let Some(Ok(Info::Pdf(pdf))) = app.attach.info.get(&src) else { return Vec::new() };
    let pages = i64::from(pdf.page_count());
    let now = i64::from(embed::shown_page(&app.attach, &at.embed, &src, pdf.page_count()));
    let page = (now + i64::from(by)).clamp(1, pages) as u32;
    app.attach.pdf_pages.insert(src, page);
    Vec::new()
}

/// "copy image" on the embed of the caret's line (M10).
pub fn copy_embed(app: &mut App) -> Vec<Command> {
    let Some(at) = app.note.as_ref().and_then(embed_at_caret) else {
        toast::info(app, NO_EMBED);
        return Vec::new();
    };
    if at.embed.kind() != Kind::Image {
        toast::info(app, NOT_AN_IMAGE);
        return Vec::new();
    }
    vec![Command::Files(FilesRequest::CopyImage { src: source_key(&at.embed.src) })]
}

/// "images: …": the next way of showing pictures, kept for this device.
pub fn cycle_images(app: &mut App) -> Vec<Command> {
    let mode = app.attach.mode.next();
    set_images(app, mode);
    toast::info(app, &format!("images: {}", mode.name()));
    vec![Command::SaveSetting { key: probe::MODE_KEY, value: Value::from(mode.name()) }]
}

/// Shows pictures `mode`'s way from the next frame (`[display] images` in settings.toml, or
/// "images: …").
pub fn set_images(app: &mut App, mode: ImagesMode) {
    app.attach.mode = mode;
    let probe = match mode {
        ImagesMode::Force(graphics) => Probe { cell: app.attach.cell, ..Probe::default() }.with(graphics),
        ImagesMode::Auto => {
            probe::cached(app.attach.cache.as_ref(), &app.attach.terminal).unwrap_or_default()
        }
    };
    app.attach.set_graphics(probe.graphics, probe.cell);
    relayout(app);
}

/// "retry": a sync run fetches the blobs this device lacks; what failed is asked again after.
pub fn retry(app: &mut App) -> Vec<Command> {
    app.attach.forget_failures();
    app.attach.sizer.forget_failures();
    relayout(app);
    vec![Command::Sync(SyncRequest::Run)]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn links_to_attachments_are_found_and_embeds_are_not_links() {
        let id = "3f2b8c1e-5a4d-4e6f-9a7b-1c2d3e4f5a6b";
        let url = format!("http://127.0.0.1:1/api/files/{id}/content");
        let line =
            format!("see [report, p. 2]({url}#page=2) and ![cat]({url}) or [web](https://example.com)");
        assert_eq!(file_links(&line), [(format!("{url}#page=2"), "report, p. 2".to_owned())]);
        assert_eq!(file_links("plain text ]( not closed"), []);
        // What "copy link to page or selection" writes, and an embed in the same brackets.
        assert_eq!(
            file_links(&format!("[[file:{id}#page=2&selection=3%2C9|a.pdf, page 2]] ![[file:{id}|a.pdf]]")),
            [(format!("file:{id}#page=2&selection=3%2C9"), "a.pdf, page 2".to_owned())]
        );
        assert_eq!(file_links("[[a note]] [[file:]]"), []);
        assert_eq!(file_links(&format!("![📄 a.pdf]({url} \"open:{url}\")")), []);
    }
}
