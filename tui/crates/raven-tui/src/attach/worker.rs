//! The files thread (M1–M11): everything about attachments that reads a disk, decodes a
//! picture or takes time. It owns its own connection to the database file and the blob cache;
//! the UI thread sends a [`FilesRequest`] and draws whatever the last [`FilesEvent`] left.
//!
//! Nothing here talks to the server. A file whose bytes are not in the cache is "unavailable";
//! the sync thread is the one that downloads it (`Engine::pull`), and the app asks again after.

use std::collections::VecDeque;
use std::fmt;
use std::io::Cursor;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use base64::Engine as _;
use crossbeam_channel::{Receiver, Sender};
use image::DynamicImage;
use ratatui_image::sliced::SlicedProtocol;
use raven_core::attachments::{
    self as text, FILE_GONE, Kind, MAX_VIDEO_BYTES, UNAVAILABLE, VIDEO_TOO_LARGE, attachment_id,
    attachment_kind, attachment_markdown, inferred_mime, stable_file_url,
};
use raven_pages::{Document, PageRenderer};
use raven_store::{BlobDir, FileAsset, Store};

use super::encode::{Encoder, Fit, cells_for};
use crate::event::Event;
use crate::export_worker::{Opener, Printer};

/// The thread's name: its panics are caught here and do not end the app (`terminal.rs`).
pub const THREAD: &str = "files";
/// The name a picture pasted from the clipboard gets (what a browser calls a pasted image).
pub const PASTED_NAME: &str = "image.png";
pub const NO_CLIPBOARD_IMAGE: &str = "there is no image on the clipboard";
pub const NOT_AN_ATTACHMENT: &str = "this picture is not an attachment";
/// Zoom is kept in ten-thousandths, so a key can be compared: this is "fit".
pub const ZOOM_ONE: u32 = 10_000;

/// How pictures reach the terminal.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum Graphics {
    /// Images are switched off: an embed is its one-line card.
    Off,
    /// Two pixels a cell, in any terminal with colours.
    #[default]
    Halfblocks,
    Kitty,
    Iterm2,
    Sixel,
}

impl Graphics {
    pub const ALL: [Self; 5] = [Self::Off, Self::Halfblocks, Self::Kitty, Self::Iterm2, Self::Sixel];

    pub const fn name(self) -> &'static str {
        match self {
            Self::Off => "off",
            Self::Halfblocks => "halfblocks",
            Self::Kitty => "kitty",
            Self::Iterm2 => "iterm2",
            Self::Sixel => "sixel",
        }
    }

    pub fn named(name: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|graphics| graphics.name() == name)
    }

    /// Real pixels, as opposed to coloured cells.
    pub const fn pixels(self) -> bool {
        matches!(self, Self::Kitty | Self::Iterm2 | Self::Sixel)
    }
}

/// One picture at one size: what the cache is keyed by.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct PictureKey {
    /// [`source_key`] of the embed's address.
    pub src: Arc<str>,
    /// The box to fit, in cells.
    pub cols: u16,
    pub rows: u16,
    /// [`ZOOM_ONE`] shows the whole picture; more shows a part of it.
    pub zoom: u32,
    /// The middle of the part shown, in thousandths of the picture.
    pub centre: (u16, u16),
    pub graphics: Graphics,
    /// A cell in pixels.
    pub cell: (u16, u16),
    /// A page of a PDF (from 1); 0 for every other source.
    pub page: u32,
    /// Inside tmux with passthrough on: the escapes are wrapped for it.
    pub tmux: bool,
    /// A strip too tall to send whole: `(first row, rows)` of it.
    pub band: Option<(u16, u16)>,
}

impl PictureKey {
    /// A whole picture fitted into `cols × rows` cells (an embed, an hnote page).
    pub fn boxed(src: Arc<str>, cols: u16, rows: u16, graphics: Graphics, cell: (u16, u16)) -> Self {
        Self {
            src,
            cols,
            rows,
            zoom: ZOOM_ONE,
            centre: (500, 500),
            graphics,
            cell,
            page: 0,
            tmux: false,
            band: None,
        }
    }

    /// A strip (`rows == 0`): the source at `zoom` × the width of `cols` cells, as tall as that
    /// makes it; cut to `cols` around `centre.0` when wider, and to `band` when that is set
    /// (the viewer sets it when [`Strip::banded`]).
    pub fn is_strip(&self) -> bool {
        self.rows == 0
    }
}

/// How tall a strip is cut, in multiples of the rows that show it, when it is too tall to send
/// whole (a picture zoomed far in).
pub const STRIP_BAND: u16 = 3;
/// A strip taller than this many screens is cut into bands.
pub const STRIP_WHOLE: u16 = 6;

/// The geometry of a strip: the source (`size`, in pixels or points) drawn `zoom` × the width
/// of `cols` cells.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Strip {
    /// The width and height the source is drawn at, in pixels.
    pub pixels: (u32, u32),
    /// The rows that height takes.
    pub rows: u16,
    /// The columns it takes (more than the view when zoomed past the width).
    pub cols: u16,
}

impl Strip {
    pub fn new(size: (u32, u32), cols: u16, zoom: u32, cell: (u16, u16)) -> Self {
        let width = (u64::from(cols.max(1)) * u64::from(cell.0.max(1)) * u64::from(zoom.max(1))
            / u64::from(ZOOM_ONE))
        .clamp(1, u64::from(raven_pages::MAX_WIDTH)) as u32;
        let height = raven_pages::height_for((f64::from(size.0.max(1)), f64::from(size.1.max(1))), width);
        let (cols, rows) = cells_for((width, height), cell);
        Self { pixels: (width, height), rows, cols }
    }

    /// Whether a view `rows` tall is sent bands of it instead of the whole.
    pub fn banded(&self, view_rows: u16) -> bool {
        self.rows > view_rows.max(1).saturating_mul(STRIP_WHOLE)
    }
}

/// A picture ready to draw: ratatui-image's rows for one protocol.
#[derive(Clone)]
pub struct Picture {
    pub rows: Arc<SlicedProtocol>,
    /// The size it takes, in cells.
    pub size: (u16, u16),
    /// A band of a strip: the row of the whole strip its first row is.
    pub first_row: u16,
}

impl fmt::Debug for Picture {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Picture({}x{})", self.size.0, self.size.1)
    }
}

/// The text of a PDF (M8): one string a page, and the outline.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PdfText {
    pub pages: Vec<String>,
    /// `(title, page, depth)`; pages count from 1.
    pub outline: Vec<(String, u32, u8)>,
    /// Each page's size in points (rounded), when a renderer opened the file: pages can be
    /// drawn as pictures. Empty: only the text layer can be shown.
    pub sizes: Vec<(u32, u32)>,
    /// Which renderer draws the pages (`coregraphics`, `pdftoppm`, `qlmanage`).
    pub renderer: Option<&'static str>,
}

impl PdfText {
    /// How many pages it has: the renderer's count, else the text layer's.
    pub fn page_count(&self) -> u32 {
        (self.sizes.len().max(self.pages.len()).max(1)) as u32
    }

    /// Page `page`'s size in points, when it can be drawn.
    pub fn size(&self, page: u32) -> Option<(u32, u32)> {
        self.sizes.get(page.checked_sub(1)? as usize).copied()
    }
}

/// What is known of an attachment once its bytes have been looked at.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Info {
    Image {
        width: u32,
        height: u32,
    },
    Pdf(Arc<PdfText>),
    /// The size of the stored thumbnail, when there is one.
    Video {
        thumbnail: Option<(u32, u32)>,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum FilesRequest {
    /// Read the file rows.
    List,
    /// Import these paths as attachments of `note`. `base` is the server the stable address is
    /// written with. `pasted` is the text the paths came from: it is handed back when none of
    /// them is a file, so a paste that only looked like a path is still pasted.
    Attach {
        note: String,
        paths: Vec<String>,
        base: String,
        pasted: Option<String>,
    },
    /// Import the picture on the system clipboard.
    AttachClipboard {
        note: String,
        base: String,
    },
    Rename {
        id: String,
        name: String,
    },
    Delete {
        id: String,
    },
    Inspect {
        src: Arc<str>,
    },
    Picture(PictureKey),
    Save {
        src: Arc<str>,
        name: String,
        path: String,
        replace: bool,
    },
    CopyImage {
        src: Arc<str>,
    },
    /// Open the original in the system's viewer or player.
    Open {
        src: Arc<str>,
    },
    /// Show these in Quick Look (`qlmanage -p`, one window for all), closing one already open.
    QuickLook {
        srcs: Vec<Arc<str>>,
    },
    /// Close the Quick Look window this app opened, if it is still open.
    CloseQuickLook,
    /// The viewer shows this page (drawn from what it had): get the pages either side ready.
    Ahead(PictureKey),
    /// Show the original in Finder (`open -R`).
    Reveal {
        src: Arc<str>,
    },
    /// Tab in a path prompt: complete what is typed.
    Complete {
        typed: String,
    },
}

#[derive(Clone, Debug)]
pub enum FilesEvent {
    Files(Arc<Vec<FileAsset>>),
    /// What an import made: the markdown of each file, and the ones that failed with why.
    Attached {
        note: String,
        markdown: Vec<String>,
        failed: Vec<String>,
    },
    /// None of the pasted paths is a file: the text is pasted as text.
    NotFiles {
        note: String,
        text: String,
    },
    Renamed(Result<String, String>),
    Deleted(Result<String, String>),
    Info {
        src: Arc<str>,
        info: Result<Info, String>,
    },
    Picture {
        key: PictureKey,
        picture: Result<Picture, String>,
    },
    Saved(Result<String, SaveError>),
    /// The picture is on the clipboard, with its size in pixels.
    CopiedImage(Result<(u32, u32), String>),
    Opened(Result<String, String>),
    /// Quick Look opened (`true`) or closed (`false`), or why it could not open.
    QuickLook(Result<bool, String>),
    Completed {
        typed: String,
        completed: String,
        candidates: Vec<String>,
    },
    /// What the terminal answered about graphics (`probe.rs`).
    Probed(super::probe::Probe),
    /// A request failed in a way that has no answer of its own.
    Failed(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SaveError {
    /// A file is already at this path; asking again with `replace` writes over it.
    Exists(String),
    Failed(String),
}

/// Pictures on the system clipboard. The app's is arboard; a test's records what it was given.
pub trait Pictures: Send {
    /// `(width, height, rgba)`.
    fn get(&mut self) -> Option<(u32, u32, Vec<u8>)>;
    fn set(&mut self, width: u32, height: u32, rgba: Vec<u8>) -> Result<(), String>;
}

/// The platform clipboard, opened on first use.
#[derive(Default)]
pub struct SystemPictures(Option<arboard::Clipboard>);

impl SystemPictures {
    fn clipboard(&mut self) -> Option<&mut arboard::Clipboard> {
        if self.0.is_none() {
            self.0 = arboard::Clipboard::new().ok();
        }
        self.0.as_mut()
    }
}

impl Pictures for SystemPictures {
    fn get(&mut self) -> Option<(u32, u32, Vec<u8>)> {
        let image = self.clipboard()?.get_image().ok()?;
        Some((image.width as u32, image.height as u32, image.bytes.into_owned()))
    }

    fn set(&mut self, width: u32, height: u32, rgba: Vec<u8>) -> Result<(), String> {
        let clipboard = self.clipboard().ok_or("the clipboard is not available")?;
        let image = arboard::ImageData { width: width as usize, height: height as usize, bytes: rgba.into() };
        clipboard.set_image(image).map_err(|error| format!("the clipboard is not available: {error}"))
    }
}

/// No clipboard for pictures (over SSH, where the text clipboard goes through OSC 52).
pub struct NoPictures;

impl Pictures for NoPictures {
    fn get(&mut self) -> Option<(u32, u32, Vec<u8>)> {
        None
    }

    fn set(&mut self, _: u32, _: u32, _: Vec<u8>) -> Result<(), String> {
        Err("copy image needs the system clipboard".to_owned())
    }
}

/// What an embed's address is to the cache: `file:<id>` for an attachment whatever server and
/// page its link names, the address itself otherwise (a `data:` picture).
pub fn source_key(src: &str) -> Arc<str> {
    match attachment_id(src) {
        Some(id) => format!("file:{id}").into(),
        None => src.split_once('#').map_or(src, |(address, _)| address).into(),
    }
}

/// The file a source key names.
pub fn file_of(src: &str) -> Option<&str> {
    src.strip_prefix("file:")
}

/// A path as typed, pasted or dropped: without the quotes and backslashes a terminal adds, and
/// without `file://`.
pub fn clean_path(text: &str) -> String {
    let text = text.trim();
    let quoted = |quote: char| text.len() >= 2 && text.starts_with(quote) && text.ends_with(quote);
    let text = if quoted('\'') || quoted('"') { &text[1..text.len() - 1] } else { text };
    if let Some(rest) = text.strip_prefix("file://") {
        let path = rest.strip_prefix("localhost").unwrap_or(rest);
        return percent_decode(path);
    }
    // A dropped path has its blanks escaped: `My\ Photo.png`.
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars();
    while let Some(c) = chars.next() {
        match (c, chars.clone().next()) {
            ('\\', Some(next)) if !next.is_alphanumeric() => {
                out.push(next);
                chars.next();
            }
            _ => out.push(c),
        }
    }
    out
}

fn percent_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut at = 0;
    while at < bytes.len() {
        let hex = |b: u8| (b as char).to_digit(16);
        if bytes[at] == b'%'
            && at + 2 < bytes.len()
            && let (Some(high), Some(low)) = (hex(bytes[at + 1]), hex(bytes[at + 2]))
        {
            out.push((high * 16 + low) as u8);
            at += 3;
        } else {
            out.push(bytes[at]);
            at += 1;
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// The words of a paste as a shell would split them: blanks separate, quotes and backslashes
/// keep a blank inside a word.
fn split_words(text: &str) -> Vec<String> {
    let mut words = Vec::new();
    let mut word = String::new();
    let mut quote: Option<char> = None;
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        match (quote, c) {
            (Some(open), c) if c == open => {
                word.push(c);
                quote = None;
            }
            (None, '\'' | '"') => {
                word.push(c);
                quote = Some(c);
            }
            (None, '\\') => {
                word.push(c);
                if let Some(next) = chars.next() {
                    word.push(next);
                }
            }
            (None, c) if c.is_whitespace() => {
                if !word.is_empty() {
                    words.push(std::mem::take(&mut word));
                }
            }
            (_, c) => word.push(c),
        }
    }
    if !word.is_empty() {
        words.push(word);
    }
    words
}

/// M1, M2: a paste that is nothing but paths of files the app attaches (a file dropped on the
/// terminal arrives like this). Decided from the text alone; whether the files exist is for
/// the files thread to find out.
pub fn pasted_paths(pasted: &str) -> Option<Vec<String>> {
    let trimmed = pasted.trim();
    if trimmed.is_empty() || trimmed.len() > 8192 {
        return None;
    }
    let one = clean_path(trimmed);
    let is_path = |path: &str| {
        let rooted = path.starts_with('/') || path.starts_with("~/");
        let name = path.rsplit('/').next().unwrap_or(path);
        rooted && !path.contains('\n') && attachment_kind(&inferred_mime(name, ""), name).is_some()
    };
    if is_path(&one) {
        return Some(vec![one]);
    }
    let words: Vec<String> = split_words(trimmed).iter().map(|word| clean_path(word)).collect();
    (words.len() > 1 && words.iter().all(|word| is_path(word))).then_some(words)
}

/// What a `data:` address holds: its type and bytes.
pub(crate) fn data_uri(src: &str) -> Option<(String, Vec<u8>)> {
    let rest = src.strip_prefix("data:")?;
    let (head, data) = rest.split_once(',')?;
    let mut parts = head.split(';');
    let mime = parts.next().unwrap_or_default().to_ascii_lowercase();
    let bytes = if parts.any(|part| part.eq_ignore_ascii_case("base64")) {
        let compact: String = data.chars().filter(|c| !c.is_whitespace()).collect();
        base64::engine::general_purpose::STANDARD
            .decode(compact.trim_end_matches('='))
            .or_else(|_| {
                base64::engine::general_purpose::STANDARD_NO_PAD.decode(compact.trim_end_matches('='))
            })
            .ok()?
    } else {
        percent_decode(data).into_bytes()
    };
    Some((mime, bytes))
}

/// The bytes behind a source, and what they are.
struct Loaded {
    name: String,
    kind: Kind,
    bytes: Vec<u8>,
    /// The original's place on disk, for a file.
    path: Option<PathBuf>,
    file: Option<FileAsset>,
}

/// The pages of a PDF as text, and its outline. A PDF the extractor cannot read (or panics on)
/// is an error, not the end of the thread.
pub fn pdf_text(bytes: &[u8]) -> Result<PdfText, String> {
    let read = std::panic::catch_unwind(|| {
        let pages = pdf_extract::extract_text_from_mem_by_pages(bytes).map_err(|error| error.to_string())?;
        let outline = pdf_extract::Document::load_mem(bytes)
            .ok()
            .and_then(|document| document.get_toc().ok())
            .map(|toc| {
                toc.toc
                    .into_iter()
                    .map(|entry| (entry.title.trim().to_owned(), entry.page as u32, entry.level as u8))
                    .collect()
            })
            .unwrap_or_default();
        Ok::<_, String>(PdfText { pages, outline, ..PdfText::default() })
    });
    match read {
        Ok(Ok(mut pdf)) => {
            for page in &mut pdf.pages {
                *page = tidy_page(page);
            }
            Ok(pdf)
        }
        Ok(Err(error)) => Err(format!("this pdf could not be read: {error}")),
        Err(_) => Err("this pdf could not be read".to_owned()),
    }
}

/// A page's text with the extractor's blank runs removed: no trailing blanks, no more than one
/// empty line in a row, none at either end.
fn tidy_page(page: &str) -> String {
    let mut lines: Vec<&str> = Vec::new();
    for line in page.lines().map(str::trim_end) {
        if line.is_empty() && lines.last().is_none_or(|last| last.is_empty()) {
            continue;
        }
        lines.push(line);
    }
    while lines.last().is_some_and(|line| line.is_empty()) {
        lines.pop();
    }
    lines.join("\n")
}

/// Tab completion of a path: the longest unambiguous continuation, and the names it could be.
pub fn complete(printer: &Printer, typed: &str) -> (String, Vec<String>) {
    let (dir_typed, prefix) = match typed.rfind('/') {
        Some(slash) => (&typed[..=slash], &typed[slash + 1..]),
        None => ("", typed),
    };
    let dir = if dir_typed.is_empty() { printer.cwd.clone() } else { printer.resolve(dir_typed) };
    let Ok(entries) = std::fs::read_dir(&dir) else { return (typed.to_owned(), Vec::new()) };
    let mut names: Vec<String> = entries
        .flatten()
        .filter_map(|entry| {
            let name = entry.file_name().to_string_lossy().into_owned();
            let hidden = name.starts_with('.') && !prefix.starts_with('.');
            let is_dir = entry.file_type().is_ok_and(|kind| kind.is_dir())
                || std::fs::metadata(entry.path()).is_ok_and(|meta| meta.is_dir());
            (name.starts_with(prefix) && !hidden).then(|| if is_dir { format!("{name}/") } else { name })
        })
        .collect();
    names.sort();
    let Some(first) = names.first() else { return (typed.to_owned(), names) };
    let mut common = first.chars().count();
    for name in &names[1..] {
        common = common.min(first.chars().zip(name.chars()).take_while(|(a, b)| a == b).count());
    }
    let shared: String = first.chars().take(common).collect();
    (format!("{dir_typed}{shared}"), names)
}

/// Rendered pages kept in memory, newest last, by `(source, page, width)` (plan v2 §3: 64 MB).
pub const PAGES_KEPT_BYTES: usize = 64 * 1024 * 1024;
/// `RAVEN_TUI_PDF_RENDERER`: only this renderer (`coregraphics`, `pdftoppm`, `qlmanage`), or
/// `none` (the text layer only). Tests use it to take the Linux path on a Mac.
pub const RENDERER_ENV: &str = "RAVEN_TUI_PDF_RENDERER";

/// The Quick Look window this run opened, so that leaving the app closes it (`close_quick_look_now`).
static QUICK_LOOK_PID: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);

/// Closes the Quick Look window this run opened, from any thread (the app is quitting).
pub fn close_quick_look_now() {
    let pid = QUICK_LOOK_PID.swap(0, std::sync::atomic::Ordering::SeqCst);
    if pid != 0 {
        terminate(pid);
    }
}

fn terminate(pid: u32) {
    if let Some(pid) = rustix::process::Pid::from_raw(pid as i32) {
        let _ = rustix::process::kill_process(pid, rustix::process::Signal::TERM);
    }
}

type PageKey = (Arc<str>, u32, u32);

pub struct Worker {
    blobs: BlobDir,
    printer: Printer,
    pictures: Box<dyn Pictures>,
    /// The picture decoded last: zooming and resizing it does not read the file again.
    decoded: Option<(Arc<str>, Arc<DynamicImage>)>,
    /// The PDF read last.
    pdf: Option<(Arc<str>, Arc<PdfText>)>,
    /// Made on the first PDF (`RAVEN_TUI_PDF_RENDERER` or every renderer of the platform).
    renderers: Option<Vec<Box<dyn PageRenderer>>>,
    only: Option<String>,
    /// The PDF open in a renderer, and which.
    document: Option<(Arc<str>, &'static str, Box<dyn Document>)>,
    /// Rendered pages, oldest first, and their bytes in total.
    pages: VecDeque<(PageKey, Arc<DynamicImage>)>,
    pages_bytes: usize,
    encoder: Encoder,
    /// Work for when the requests are answered: the pages next to the one just shown.
    later: Vec<PictureKey>,
    /// Pictures already handed over (the newest few hundred): not made again ahead.
    handed: std::collections::VecDeque<PictureKey>,
    quick_look: Option<std::process::Child>,
    /// A Quick Look is open (recorded only, when the opener is `None`, in tests).
    quick_look_shown: bool,
    /// Every original handed to the system's viewer, in order (a test reads it).
    pub opened: Vec<PathBuf>,
    /// Every Quick Look asked for (its files), and how many were closed (a test reads them).
    pub quick_looks: Vec<Vec<PathBuf>>,
    pub quick_looks_closed: usize,
    /// Every file shown in Finder.
    pub revealed: Vec<PathBuf>,
    /// How many pages were rendered (not taken from a cache).
    pub rendered: Vec<(u32, u32)>,
}

impl Drop for Worker {
    fn drop(&mut self) {
        self.close_quick_look();
    }
}

impl Worker {
    pub fn new(blobs: BlobDir, printer: Printer, pictures: Box<dyn Pictures>) -> Self {
        let only = std::env::var(RENDERER_ENV).ok().filter(|name| !name.is_empty());
        Self {
            blobs,
            printer,
            pictures,
            decoded: None,
            pdf: None,
            renderers: None,
            only,
            document: None,
            pages: VecDeque::new(),
            pages_bytes: 0,
            encoder: Encoder::new(),
            later: Vec::new(),
            handed: std::collections::VecDeque::new(),
            quick_look: None,
            quick_look_shown: false,
            opened: Vec::new(),
            quick_looks: Vec::new(),
            quick_looks_closed: 0,
            revealed: Vec::new(),
            rendered: Vec::new(),
        }
    }

    /// Only the renderer named (or none at all, `"none"`), as `RAVEN_TUI_PDF_RENDERER` does.
    pub fn use_renderers(&mut self, only: Option<&str>) {
        self.only = Some(only.unwrap_or_default().to_owned()).filter(|name| !name.is_empty());
        self.renderers = None;
        self.document = None;
        self.pdf = None;
        self.pages.clear();
        self.pages_bytes = 0;
    }

    fn list(store: &Store) -> FilesEvent {
        match store.list_files() {
            Ok(files) => FilesEvent::Files(Arc::new(files)),
            Err(error) => FilesEvent::Failed(format!("the attachments were not read: {error}")),
        }
    }

    fn load(&self, store: &Store, src: &str) -> Result<Loaded, String> {
        if let Some(id) = file_of(src) {
            let file = store.get_file(id).map_err(|error| error.to_string())?.ok_or(FILE_GONE)?;
            let kind = attachment_kind(&file.mime_type, &file.name).ok_or(FILE_GONE)?;
            let rel = file.original_rel();
            let bytes = self.blobs.read(&rel).ok_or(UNAVAILABLE)?;
            return Ok(Loaded {
                name: file.name.clone(),
                kind,
                bytes,
                path: Some(self.blobs.path(&rel)),
                file: Some(file),
            });
        }
        // Phase 9: a handwritten page's preview, fetched into the cache by the remote thread
        // (with its imported background after `|bg=`, V6).
        if let Some(rest) = src.strip_prefix(crate::hnotes::PREVIEW_SOURCE) {
            let rel = rest.split_once(crate::hnotes::BACKGROUND_MARK).map_or(rest, |(preview, _)| preview);
            let bytes = self.blobs.read(rel).ok_or(UNAVAILABLE)?;
            let name = rel.rsplit('/').next().unwrap_or("page").to_owned();
            return Ok(Loaded {
                name,
                kind: Kind::Image,
                bytes,
                path: Some(self.blobs.path(rel)),
                file: None,
            });
        }
        let (mime, bytes) = data_uri(src).ok_or(NOT_AN_ATTACHMENT)?;
        let kind = attachment_kind(&mime, "").ok_or(NOT_AN_ATTACHMENT)?;
        let ext = mime.rsplit('/').next().unwrap_or("bin").split('+').next().unwrap_or("bin");
        Ok(Loaded { name: format!("{}.{ext}", kind.name()), kind, bytes, path: None, file: None })
    }

    /// The bytes a picture is made of: the image itself, or the stored thumbnail of a video.
    fn picture_bytes(&self, loaded: Loaded) -> Result<Vec<u8>, String> {
        match (loaded.kind, loaded.file) {
            (Kind::Image, _) => Ok(loaded.bytes),
            (_, Some(file)) if file.has_thumbnail => {
                self.blobs.read(&file.thumbnail_rel()).ok_or_else(|| UNAVAILABLE.to_owned())
            }
            _ => Err("no preview".to_owned()),
        }
    }

    fn image(&mut self, store: &Store, src: &Arc<str>) -> Result<Arc<DynamicImage>, String> {
        if let Some((held, image)) = &self.decoded
            && held == src
        {
            return Ok(image.clone());
        }
        let bytes = self.picture_bytes(self.load(store, src)?)?;
        let mut image = image::load_from_memory(&bytes)
            .map_err(|error| format!("this picture could not be read: {error}"))?;
        // A handwritten page whose preview is only ink (it has transparent pixels) is drawn on
        // its imported background (plan v2 §3: the background check).
        if let Some((_, background)) = src.split_once(crate::hnotes::BACKGROUND_MARK)
            && let Some(bytes) = self.blobs.read(background)
            && let Ok(paper) = image::load_from_memory(&bytes)
        {
            image = on_background(image, &paper);
        }
        let image = Arc::new(image);
        self.decoded = Some((src.clone(), image.clone()));
        Ok(image)
    }

    /// The PDF behind `src`, open in the first renderer that takes it.
    fn document(&mut self, store: &Store, src: &Arc<str>) -> Result<(&'static str, &dyn Document), String> {
        if self.document.as_ref().is_none_or(|(held, _, _)| held != src) {
            self.document = None;
            let loaded = self.load(store, src)?;
            if loaded.kind != Kind::Pdf {
                return Err("not a pdf".to_owned());
            }
            // CoreGraphics logs on a file that is not a PDF at all — on the terminal's screen.
            if !loaded.bytes.windows(5).take(1024).any(|window| window == b"%PDF-") {
                return Err("this pdf could not be read".to_owned());
            }
            let only = self.only.clone();
            let renderers = self.renderers.get_or_insert_with(|| raven_pages::chain(only.as_deref()));
            let (name, document) = raven_pages::open(renderers, &loaded.bytes)?;
            self.document = Some((src.clone(), name, document));
        }
        let (_, name, document) = self.document.as_ref().expect("just opened");
        Ok((*name, document.as_ref()))
    }

    fn inspect(&mut self, store: &Store, src: &Arc<str>) -> Result<Info, String> {
        let loaded = self.load(store, src)?;
        match loaded.kind {
            Kind::Image => {
                let (width, height) = dimensions(&loaded.bytes)?;
                Ok(Info::Image { width, height })
            }
            Kind::Pdf => {
                if let Some((held, pdf)) = &self.pdf
                    && held == src
                {
                    return Ok(Info::Pdf(pdf.clone()));
                }
                let mut pdf = pdf_text(&loaded.bytes).unwrap_or_default();
                if let Ok((name, document)) = self.document(store, src) {
                    let count = document.pages().unwrap_or(pdf.pages.len().max(1) as u32);
                    let first = document.page_size(1);
                    pdf.sizes = (1..=count)
                        .map(|page| {
                            let (w, h) = document.page_size(page).or(first).unwrap_or((612.0, 792.0));
                            (w.round() as u32, h.round() as u32)
                        })
                        .collect();
                    pdf.renderer = Some(name);
                }
                if pdf.pages.is_empty() && pdf.sizes.is_empty() {
                    // Neither its text nor its pages: what the text reader says.
                    pdf_text(&loaded.bytes)?;
                }
                let pdf = Arc::new(pdf);
                self.pdf = Some((src.clone(), pdf.clone()));
                Ok(Info::Pdf(pdf))
            }
            Kind::Video => {
                let thumbnail = self.picture_bytes(loaded).ok().and_then(|bytes| dimensions(&bytes).ok());
                Ok(Info::Video { thumbnail })
            }
        }
    }

    /// Page `page` of the PDF `src` at `width` px: from memory, from the disk cache, or rendered.
    fn page_image(
        &mut self,
        store: &Store,
        src: &Arc<str>,
        page: u32,
        width: u32,
    ) -> Result<Arc<DynamicImage>, String> {
        let key: PageKey = (src.clone(), page, width);
        if let Some(at) = self.pages.iter().position(|(held, _)| *held == key) {
            let entry = self.pages.remove(at).expect("found");
            let image = entry.1.clone();
            self.pages.push_back(entry);
            return Ok(image);
        }
        let disk = file_of(src).map(|id| format!("files/{id}/pages/{page}-{width}.png"));
        let cached = disk
            .as_ref()
            .and_then(|rel| self.blobs.read(rel))
            .and_then(|bytes| image::load_from_memory(&bytes).ok());
        let image = match cached {
            Some(image) => image,
            None => {
                let (renderer, document) = self.document(store, src)?;
                let rendered = document.render(page, width)?;
                let image = image::RgbaImage::from_raw(rendered.width, rendered.height, rendered.rgba)
                    .map(DynamicImage::ImageRgba8)
                    .ok_or("the page came back the wrong size")?;
                self.rendered.push((page, width));
                // CoreGraphics renders a page in a few ms, faster than reading a PNG back; the
                // pages the slow renderers (a process a page) made are kept on disk too.
                if renderer != "coregraphics"
                    && let Some(rel) = &disk
                {
                    let mut png = Vec::new();
                    if image.write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png).is_ok() {
                        let _ = self.blobs.write(rel, &png);
                    }
                }
                image
            }
        };
        let image = Arc::new(image);
        self.pages_bytes += image.as_bytes().len();
        self.pages.push_back((key, image.clone()));
        while self.pages_bytes > PAGES_KEPT_BYTES && self.pages.len() > 1 {
            if let Some((_, old)) = self.pages.pop_front() {
                self.pages_bytes = self.pages_bytes.saturating_sub(old.as_bytes().len());
            }
        }
        Ok(image)
    }

    fn picture(&mut self, store: &Store, key: &PictureKey) -> Result<Picture, String> {
        if key.graphics == Graphics::Off {
            return Err("images are switched off".to_owned());
        }
        let (source, strip) = if key.page > 0 {
            let pdf = match self.inspect(store, &key.src)? {
                Info::Pdf(pdf) => pdf,
                _ => return Err("not a pdf".to_owned()),
            };
            let size = pdf.size(key.page).ok_or("this pdf's pages cannot be drawn here")?;
            let width = if key.is_strip() {
                Strip::new(size, key.cols, key.zoom, key.cell).pixels.0
            } else {
                super::encode::fitted_pixels(size, Fit { cols: key.cols, rows: key.rows }, key.cell).0
            };
            let image = self.page_image(store, &key.src, key.page, width)?;
            (image, key.is_strip().then(|| Strip::new(size, key.cols, key.zoom, key.cell)))
        } else {
            let image = self.image(store, &key.src)?;
            let strip = key
                .is_strip()
                .then(|| Strip::new((image.width(), image.height()), key.cols, key.zoom, key.cell));
            (image, strip)
        };
        let Some(strip) = strip else {
            // A box: the whole picture fitted in.
            let hnote = key.src.starts_with(crate::hnotes::PREVIEW_SOURCE);
            let shrink = |cells: (u16, u16)| {
                // A handwritten page in half-blocks: shrunk here, keeping the ink (`ink.rs`),
                // instead of a plain resize, which washes thin strokes out.
                DynamicImage::ImageRgb8(super::ink::shrink(
                    &source.to_rgb8(),
                    u32::from(cells.0.max(1)),
                    u32::from(cells.1.max(1)) * 2,
                ))
            };
            let small: Option<&dyn Fn((u16, u16)) -> DynamicImage> = if hnote { Some(&shrink) } else { None };
            let (rows, size) = self.encoder.sliced(
                &source,
                Fit { cols: key.cols.max(1), rows: key.rows.max(1) },
                key.cell,
                key.graphics,
                key.tmux,
                small,
            )?;
            return Ok(Picture { rows: Arc::new(rows), size, first_row: 0 });
        };
        // A strip: the source at the strip's width, cut to the view's columns around the
        // centre, and to a band of rows when it is too tall to send whole. The cut is made in
        // the source's pixels and scaled once (half-blocks scale it themselves, and a
        // handwritten page keeps its ink, as in a box).
        let (strip_w, strip_h) = strip.pixels;
        let cell_w = u32::from(key.cell.0.max(1));
        let cell_h = u32::from(key.cell.1.max(1));
        let view_w = u32::from(key.cols.max(1)) * cell_w;
        let x = if strip_w > view_w {
            let middle = u64::from(strip_w) * u64::from(key.centre.0.min(1000)) / 1000;
            (middle.saturating_sub(u64::from(view_w / 2)) as u32).min(strip_w - view_w)
        } else {
            0
        };
        let w = strip_w.min(view_w);
        let (first_row, y, h) = match key.band {
            Some((first, rows)) => {
                let first = first.min(strip.rows.saturating_sub(1));
                let y = (u32::from(first) * cell_h).min(strip_h.saturating_sub(1));
                (first, y, (u32::from(rows.max(1)) * cell_h).min(strip_h - y))
            }
            None => (0, 0, strip_h),
        };
        let (sw, sh) = (f64::from(source.width()), f64::from(source.height()));
        let (fx, fy) = (sw / f64::from(strip_w.max(1)), sh / f64::from(strip_h.max(1)));
        let part = |at: u32, f: f64, most: f64| ((f64::from(at) * f).round().min(most)) as u32;
        let (cx, cy) = (part(x, fx, sw - 1.0), part(y, fy, sh - 1.0));
        let cw = (part(x + w, fx, sw) - cx).max(1);
        let ch = (part(y + h, fy, sh) - cy).max(1);
        let cut = if (cx, cy, cw, ch) == (0, 0, source.width(), source.height()) {
            (*source).clone()
        } else {
            source.crop_imm(cx, cy, cw, ch)
        };
        let cut = if key.graphics == Graphics::Halfblocks || (cut.width(), cut.height()) == (w, h) {
            cut
        } else {
            cut.resize_exact(w, h, image::imageops::FilterType::Triangle)
        };
        let (cols, rows_px) = cells_for((w, h), key.cell);
        let shrink = |cells: (u16, u16)| {
            DynamicImage::ImageRgb8(super::ink::shrink(
                &cut.to_rgb8(),
                u32::from(cells.0.max(1)),
                u32::from(cells.1.max(1)) * 2,
            ))
        };
        let hnote = key.src.starts_with(crate::hnotes::PREVIEW_SOURCE);
        let small: Option<&dyn Fn((u16, u16)) -> DynamicImage> = if hnote { Some(&shrink) } else { None };
        // The box is exactly the cut's cells: nothing is scaled again but to the protocol's own
        // rounding.
        let fit = Fit { cols, rows: rows_px };
        let (rows, size) = self.encoder.sliced(&cut, fit, key.cell, key.graphics, key.tmux, small)?;
        Ok(Picture { rows: Arc::new(rows), size, first_row })
    }

    /// The neighbours of a page just drawn, made ready while nothing is asked.
    fn plan_neighbours(&mut self, key: &PictureKey) {
        if key.page == 0 {
            return;
        }
        let count =
            self.pdf.as_ref().filter(|(src, _)| *src == key.src).map_or(0, |(_, pdf)| pdf.page_count());
        self.later.clear();
        for page in [key.page + 1, key.page.wrapping_sub(1)] {
            if page >= 1 && page <= count {
                self.later.push(PictureKey { page, ..key.clone() });
            }
        }
    }

    /// What is done once the requests in hand are answered: the pages next to the one shown
    /// are rendered and drawn ahead, so `]` finds them (plan v2 §3: "within one frame").
    pub fn idle(&mut self, store: &mut Store) -> Vec<FilesEvent> {
        let later = std::mem::take(&mut self.later);
        let mut out = Vec::new();
        for key in later {
            if self.handed.contains(&key) {
                continue;
            }
            if let Ok(picture) = self.picture(store, &key) {
                self.hand(&key);
                out.push(FilesEvent::Picture { key, picture: Ok(picture) });
            }
        }
        out
    }

    fn hand(&mut self, key: &PictureKey) {
        self.handed.push_back(key.clone());
        if self.handed.len() > 256 {
            self.handed.pop_front();
        }
    }

    /// Where Quick Look, `o` and `F` find a source: the original, or a `.png` copy of a cached
    /// handwritten page (whose cache name has no extension).
    fn shown_path(&self, store: &Store, src: &str) -> Result<(String, PathBuf), String> {
        let loaded = self.load(store, src)?;
        let mut path = loaded.path.clone().ok_or("save it first: this picture is not a file")?;
        if src.starts_with(crate::hnotes::PREVIEW_SOURCE) {
            path = temp_copy(&loaded.name, &loaded.bytes)?;
        }
        Ok((loaded.name, path))
    }

    fn close_quick_look(&mut self) -> bool {
        if !std::mem::take(&mut self.quick_look_shown) {
            return false;
        }
        if let Some(mut child) = self.quick_look.take() {
            let _ = QUICK_LOOK_PID.compare_exchange(
                child.id(),
                0,
                std::sync::atomic::Ordering::SeqCst,
                std::sync::atomic::Ordering::SeqCst,
            );
            terminate(child.id());
            let _ = child.wait();
        }
        self.quick_looks_closed += 1;
        true
    }

    /// `qlmanage -p` on the sources (plan v2 §3): detached from the terminal (no stdin,
    /// stdout or stderr), its pid kept so Space / Esc / q close it again. It takes no keyboard
    /// focus, so the keys keep coming here.
    fn quick_look(&mut self, store: &Store, srcs: &[Arc<str>]) -> Result<bool, String> {
        self.close_quick_look();
        let paths = srcs
            .iter()
            .map(|src| self.shown_path(store, src).map(|(_, path)| path))
            .collect::<Result<Vec<_>, _>>()?;
        if paths.is_empty() {
            return Err("nothing to show".to_owned());
        }
        self.quick_looks.push(paths.clone());
        let mut command = match &self.printer.opener {
            Opener::None => {
                self.quick_look_shown = true;
                return Ok(true);
            }
            // A test's recording script stands in for qlmanage: it gets the same arguments.
            Opener::Program(program) => std::process::Command::new(program),
            Opener::System if cfg!(target_os = "macos") => std::process::Command::new("/usr/bin/qlmanage"),
            Opener::System => return Err("quick look needs macOS · o opens it".to_owned()),
        };
        let child = command
            .arg("-p")
            .args(&paths)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()
            .map_err(|error| format!("quick look did not open: {error}"))?;
        QUICK_LOOK_PID.store(child.id(), std::sync::atomic::Ordering::SeqCst);
        self.quick_look = Some(child);
        self.quick_look_shown = true;
        Ok(true)
    }

    /// `F`: the original in Finder (`open -R`), or its folder elsewhere.
    fn reveal(&mut self, store: &Store, src: &str) -> Result<String, String> {
        let (name, path) = self.shown_path(store, src)?;
        self.revealed.push(path.clone());
        let mut command = match &self.printer.opener {
            Opener::None => return Ok(name),
            Opener::Program(program) => {
                let mut command = std::process::Command::new(program);
                command.arg("-R").arg(&path);
                command
            }
            Opener::System if cfg!(target_os = "macos") => {
                let mut command = std::process::Command::new("open");
                command.arg("-R").arg(&path);
                command
            }
            Opener::System => {
                let mut command = std::process::Command::new("xdg-open");
                command.arg(path.parent().unwrap_or(&path));
                command
            }
        };
        command
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()
            .map(|_| name)
            .map_err(|error| format!("could not show it: {error}"))
    }

    fn attach_one(&self, store: &mut Store, typed: &str, base: &str) -> Result<String, Option<String>> {
        let path = self.printer.resolve(&clean_path(typed));
        let name = path.file_name().map(|name| name.to_string_lossy().into_owned()).unwrap_or_default();
        // `Err(None)`: not a file at all.
        let meta = std::fs::metadata(&path).ok().filter(std::fs::Metadata::is_file).ok_or(None)?;
        let mime = inferred_mime(&name, "");
        let because = |why: &str| Some(format!("{name} ({why})"));
        let kind = attachment_kind(&mime, &name).ok_or_else(|| because("not an image, a video or a pdf"))?;
        if kind == Kind::Video && meta.len() > MAX_VIDEO_BYTES {
            return Err(because(VIDEO_TOO_LARGE));
        }
        let bytes = std::fs::read(&path).map_err(|error| because(&error.to_string()))?;
        let id = store
            .create_file_from_bytes(&self.blobs, &name, &mime, &bytes)
            .map_err(|error| because(&error.to_string()))?;
        Ok(attachment_markdown(&name, &stable_file_url(base, &id), &mime))
    }

    fn save(
        &self,
        store: &Store,
        src: &str,
        name: &str,
        typed: &str,
        replace: bool,
    ) -> Result<String, SaveError> {
        let loaded = self.load(store, src).map_err(SaveError::Failed)?;
        let mut path = self.printer.resolve(&clean_path(typed));
        if path.is_dir() || typed.trim_end().ends_with('/') {
            path.push(if name.is_empty() { loaded.name.as_str() } else { name });
        }
        let shown = path.to_string_lossy().into_owned();
        if path.exists() && !replace {
            return Err(SaveError::Exists(typed.to_owned()));
        }
        std::fs::write(&path, &loaded.bytes).map_err(|error| SaveError::Failed(error.to_string()))?;
        Ok(shown)
    }

    fn open(&mut self, store: &Store, src: &str) -> Result<String, String> {
        let loaded = self.load(store, src)?;
        let mut path = loaded.path.clone().ok_or("save it first: this picture is not a file")?;
        // A handwritten page sits in the cache under a name with no extension, which the
        // system viewer would not know: it is opened from a copy in the temp dir, as a .png.
        if src.starts_with(crate::hnotes::PREVIEW_SOURCE) {
            path = temp_copy(&loaded.name, &loaded.bytes)?;
        }
        self.opened.push(path.clone());
        let program: PathBuf = match &self.printer.opener {
            Opener::None => return Ok(loaded.name),
            Opener::Program(program) => program.clone(),
            Opener::System if cfg!(target_os = "macos") => "open".into(),
            Opener::System => "xdg-open".into(),
        };
        std::process::Command::new(program)
            .arg(&path)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()
            .map(|_| loaded.name)
            .map_err(|error| format!("could not open it: {error}"))
    }

    /// Carries out one request.
    pub fn answer(&mut self, store: &mut Store, request: FilesRequest) -> Vec<FilesEvent> {
        match request {
            FilesRequest::List => vec![Self::list(store)],
            FilesRequest::Attach { note, paths, base, pasted } => {
                let (mut markdown, mut failed, mut files) = (Vec::new(), Vec::new(), 0);
                for path in &paths {
                    match self.attach_one(store, path, &base) {
                        Ok(text) => {
                            markdown.push(text);
                            files += 1;
                        }
                        Err(Some(why)) => {
                            failed.push(why);
                            files += 1;
                        }
                        Err(None) => failed.push(format!("{} (no such file)", clean_path(path))),
                    }
                }
                if files == 0
                    && let Some(text) = pasted
                {
                    return vec![FilesEvent::NotFiles { note, text }];
                }
                vec![FilesEvent::Attached { note, markdown, failed }, Self::list(store)]
            }
            FilesRequest::AttachClipboard { note, base } => {
                let made = self.pictures.get().ok_or_else(|| NO_CLIPBOARD_IMAGE.to_owned()).and_then(
                    |(width, height, rgba)| {
                        let image =
                            image::RgbaImage::from_raw(width, height, rgba).ok_or(NO_CLIPBOARD_IMAGE)?;
                        let mut png = Vec::new();
                        image
                            .write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png)
                            .map_err(|error| error.to_string())?;
                        let id = store
                            .create_file_from_bytes(&self.blobs, PASTED_NAME, "image/png", &png)
                            .map_err(|error| error.to_string())?;
                        Ok(attachment_markdown(PASTED_NAME, &stable_file_url(&base, &id), "image/png"))
                    },
                );
                match made {
                    Ok(text) => {
                        vec![
                            FilesEvent::Attached { note, markdown: vec![text], failed: Vec::new() },
                            Self::list(store),
                        ]
                    }
                    Err(why) => vec![FilesEvent::Failed(why)],
                }
            }
            FilesRequest::Rename { id, name } => {
                let renamed =
                    text::valid_file_name(&name).map_err(str::to_owned).and_then(|name| {
                        match store.rename_file(&id, &name) {
                            Ok(Some(file)) => Ok(file.name),
                            Ok(None) => Err(FILE_GONE.to_owned()),
                            Err(error) => Err(error.to_string()),
                        }
                    });
                vec![FilesEvent::Renamed(renamed), Self::list(store)]
            }
            FilesRequest::Delete { id } => {
                let name = store.get_file(&id).ok().flatten().map(|file| file.name).unwrap_or_default();
                let deleted = store.delete_file(&id).map(|()| name).map_err(|error| error.to_string());
                vec![FilesEvent::Deleted(deleted), Self::list(store)]
            }
            FilesRequest::Inspect { src } => {
                let info = self.inspect(store, &src);
                vec![FilesEvent::Info { src, info }]
            }
            FilesRequest::Picture(key) => {
                let picture = self.picture(store, &key);
                if picture.is_ok() {
                    self.hand(&key);
                    self.plan_neighbours(&key);
                }
                vec![FilesEvent::Picture { key, picture }]
            }
            FilesRequest::Save { src, name, path, replace } => {
                vec![FilesEvent::Saved(self.save(store, &src, &name, &path, replace))]
            }
            FilesRequest::CopyImage { src } => {
                let copied = self.image(store, &src).and_then(|image| {
                    let rgba = image.to_rgba8();
                    let (width, height) = rgba.dimensions();
                    self.pictures.set(width, height, rgba.into_raw()).map(|()| (width, height))
                });
                vec![FilesEvent::CopiedImage(copied)]
            }
            FilesRequest::Open { src } => vec![FilesEvent::Opened(self.open(store, &src))],
            FilesRequest::QuickLook { srcs } => vec![FilesEvent::QuickLook(self.quick_look(store, &srcs))],
            FilesRequest::Ahead(key) => {
                self.plan_neighbours(&key);
                Vec::new()
            }
            FilesRequest::CloseQuickLook => {
                if self.close_quick_look() {
                    vec![FilesEvent::QuickLook(Ok(false))]
                } else {
                    Vec::new()
                }
            }
            FilesRequest::Reveal { src } => vec![FilesEvent::Opened(self.reveal(store, &src))],
            FilesRequest::Complete { typed } => {
                let (completed, candidates) = complete(&self.printer, &typed);
                vec![FilesEvent::Completed { typed, completed, candidates }]
            }
        }
    }
}

/// Writes a picture to `<temp dir>/raven-tui/<name>.<its format's extension>` for the system
/// viewer, and returns where.
pub fn temp_copy(name: &str, bytes: &[u8]) -> Result<PathBuf, String> {
    let ext = image::guess_format(bytes)
        .ok()
        .and_then(|format| format.extensions_str().first().copied())
        .unwrap_or("png");
    let safe: String =
        name.chars().map(|c| if c.is_ascii_alphanumeric() || c == '-' { c } else { '-' }).collect();
    let dir = std::env::temp_dir().join("raven-tui");
    std::fs::create_dir_all(&dir).map_err(|error| format!("could not open it: {error}"))?;
    let path = dir.join(format!("raven-page-{safe}.{ext}"));
    std::fs::write(&path, bytes).map_err(|error| format!("could not open it: {error}"))?;
    Ok(path)
}

fn dimensions(bytes: &[u8]) -> Result<(u32, u32), String> {
    image::ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|error| error.to_string())?
        .into_dimensions()
        .map_err(|error| format!("this picture could not be read: {error}"))
}

/// A handwritten page's preview on its imported background: a preview with transparent
/// pixels (ink only, as older clients exported it) is laid over the background scaled to its
/// size; an opaque one already holds the background (ravenh composites it) and is kept.
pub fn on_background(preview: DynamicImage, background: &DynamicImage) -> DynamicImage {
    let ink = preview.to_rgba8();
    if ink.pixels().all(|pixel| pixel[3] == 255) {
        return preview;
    }
    let mut paper =
        background.resize_exact(ink.width(), ink.height(), image::imageops::FilterType::Triangle).to_rgba8();
    image::imageops::overlay(&mut paper, &ink, 0, 0);
    DynamicImage::ImageRgba8(paper)
}

/// What the thread is started with.
pub struct Launch {
    pub db_path: PathBuf,
    pub blobs_dir: PathBuf,
    pub printer: Printer,
    pub pictures: Box<dyn Pictures>,
}

/// Starts the thread. It ends when the sender is dropped and is not waited for at exit: a
/// write it makes is one statement, and SQLite keeps or drops that whole.
pub fn spawn(launch: Launch, requests: Receiver<FilesRequest>, events: Sender<Event>) {
    let _ = std::thread::Builder::new().name(THREAD.to_owned()).spawn(move || {
        let mut worker = Worker::new(BlobDir::new(launch.blobs_dir), launch.printer, launch.pictures);
        let mut store: Option<Store> = None;
        for request in requests.iter() {
            // Opened on the first request, after the store thread has made the database.
            if store.is_none() {
                store = Store::open(Path::new(&launch.db_path)).ok();
            }
            let Some(open) = store.as_mut() else {
                let failed = FilesEvent::Failed("the attachments were not read".to_owned());
                if events.send(Event::Files(failed)).is_err() {
                    break;
                }
                continue;
            };
            let answered =
                std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| worker.answer(open, request)))
                    .unwrap_or_else(|_| {
                        // What the panic left half done is dropped with the caches.
                        worker.decoded = None;
                        worker.pdf = None;
                        worker.document = None;
                        vec![FilesEvent::Failed("an attachment could not be read".to_owned())]
                    });
            for event in answered {
                if events.send(Event::Files(event)).is_err() {
                    return;
                }
            }
            // Nothing else asked: the pages next to the one shown are made ready.
            if requests.is_empty() {
                let ahead = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| worker.idle(open)))
                    .unwrap_or_default();
                for event in ahead {
                    if events.send(Event::Files(event)).is_err() {
                        return;
                    }
                }
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_dropped_path_loses_its_quotes_escapes_and_scheme() {
        assert_eq!(clean_path("  /tmp/a.png \n"), "/tmp/a.png");
        assert_eq!(clean_path("'/tmp/my photo.png'"), "/tmp/my photo.png");
        assert_eq!(clean_path("\"/tmp/my photo.png\""), "/tmp/my photo.png");
        assert_eq!(clean_path("/tmp/my\\ photo\\(1\\).png"), "/tmp/my photo(1).png");
        assert_eq!(clean_path("file:///tmp/my%20photo.png"), "/tmp/my photo.png");
        assert_eq!(clean_path("file://localhost/tmp/a.pdf"), "/tmp/a.pdf");
        // A Windows-style path keeps its backslashes: they come before letters.
        assert_eq!(clean_path("C:\\tmp\\a.png"), "C:\\tmp\\a.png");
    }

    #[test]
    fn a_paste_is_paths_only_when_every_word_is_an_attachable_file() {
        assert_eq!(pasted_paths("/tmp/a.png"), Some(vec!["/tmp/a.png".to_owned()]));
        assert_eq!(pasted_paths("~/Pictures/cat.JPG\n"), Some(vec!["~/Pictures/cat.JPG".to_owned()]));
        assert_eq!(pasted_paths("'/tmp/my photo.png'"), Some(vec!["/tmp/my photo.png".to_owned()]));
        assert_eq!(
            pasted_paths("/tmp/a\\ b.png /tmp/c.pdf '/tmp/d e.mp4'"),
            Some(vec!["/tmp/a b.png".to_owned(), "/tmp/c.pdf".to_owned(), "/tmp/d e.mp4".to_owned()])
        );
        // Text, a relative path, a file the app does not attach, a path among words.
        assert_eq!(pasted_paths("see /tmp/a.png"), None);
        assert_eq!(pasted_paths("a.png"), None);
        assert_eq!(pasted_paths("/tmp/notes.txt"), None);
        assert_eq!(pasted_paths("/tmp/a.png and more"), None);
        assert_eq!(pasted_paths("line one\n/tmp/a.png"), None);
        assert_eq!(pasted_paths(""), None);
    }

    #[test]
    fn a_source_is_keyed_by_its_file_whatever_the_server_and_the_page() {
        let id = "3f2b8c1e-5a4d-4e6f-9a7b-1c2d3e4f5a6b";
        let key = source_key(&format!("http://127.0.0.1:1/api/files/{id}/content#page=2"));
        assert_eq!(&*key, format!("file:{id}"));
        assert_eq!(file_of(&key), Some(id));
        assert_eq!(&*source_key("data:image/png;base64,AAAA"), "data:image/png;base64,AAAA");
        assert_eq!(file_of("data:image/png;base64,AAAA"), None);
    }

    #[test]
    fn a_data_address_gives_its_type_and_bytes() {
        assert_eq!(data_uri("data:image/png;base64,aGk="), Some(("image/png".to_owned(), b"hi".to_vec())));
        assert_eq!(data_uri("data:text/plain,a%20b"), Some(("text/plain".to_owned(), b"a b".to_vec())));
        assert_eq!(data_uri("http://x/y.png"), None);
    }

    #[test]
    fn a_page_of_pdf_text_loses_its_blank_runs() {
        assert_eq!(tidy_page("\n\n  Title  \n\n\n\nbody \n\n"), "  Title\n\nbody");
    }

    #[test]
    fn completion_takes_the_longest_unambiguous_step() {
        let dir = tempfile::tempdir().expect("temp dir");
        for name in ["report-a.pdf", "report-b.pdf", "cat.png", ".hidden.png"] {
            std::fs::write(dir.path().join(name), b"x").expect("a file");
        }
        std::fs::create_dir(dir.path().join("pictures")).expect("a folder");
        let printer = Printer {
            desktop_bin: None,
            opener: Opener::None,
            home: Some(dir.path().to_path_buf()),
            path_var: None,
            cwd: dir.path().to_path_buf(),
        };
        assert_eq!(complete(&printer, "~/rep").0, "~/report-");
        assert_eq!(complete(&printer, "~/rep").1, ["report-a.pdf", "report-b.pdf"]);
        assert_eq!(complete(&printer, "~/c").0, "~/cat.png");
        assert_eq!(complete(&printer, "pic").0, "pictures/");
        assert_eq!(complete(&printer, "~/zzz"), ("~/zzz".to_owned(), Vec::new()));
        // Hidden files are offered only when asked for.
        assert_eq!(complete(&printer, "~/.h").0, "~/.hidden.png");
        assert_eq!(complete(&printer, "~/").1.len(), 4);
    }
}
