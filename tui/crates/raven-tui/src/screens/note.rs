//! The note pane: one note on the editor core, in live preview, source or reading mode (W6,
//! E1–E3). The core decides what each row holds (`raven_core::editor::layout`); this file turns
//! faces into colours and paints rows, the formatting toolbar (W8) and the find bar (E11).
//! The title is shown above the text; renaming and tabs come in later phases.

use crossterm::event::{KeyModifiers, MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Alignment, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::text::Line;
use ratatui::widgets::Block;
use raven_core::Note;
use raven_core::app_links::{LinearIssueRef, format_linear_issue_link};
use raven_core::editor::{Action, Editor, Face, Fill, Follow, Mode, Motion, PastedLink, TableMenu, ViewRow};
use serde_json::Value;

use super::{NOTE, ScreenSpec, find_bar, fit, strip, toolbar};
use crate::app::App;
use crate::event::{Command, StoreRequest, SyncRequest};
use crate::keymap::Context;
use crate::refine;
use crate::theme::Theme;

pub const SCREEN: ScreenSpec = ScreenSpec { id: NOTE, context: Some(Context::Editor), render, mouse, text };

pub const NO_FILE: &str = "no file is open";
/// The desktop's text column is 700 px wide with at least 32 px either side; in cells.
const TEXT_COLUMNS: u16 = 88;
const SIDE_PADDING: u16 = 4;
const WHEEL_ROWS: i32 = 3;
/// A second press on the same cell within this time is a double click, a third a triple.
const MULTI_CLICK_MS: u64 = 400;

/// The note that is open.
pub struct Open {
    pub id: String,
    pub title: String,
    pub editor: Editor,
    /// The editor revision the store has.
    pub saved_revision: u64,
    /// When the text last changed, if it has not been sent to the store since.
    pub dirty_at: Option<u64>,
    /// A save the store has not answered yet: its sequence number and the revision it carries.
    pub in_flight: Option<(u64, u64)>,
    /// The find bar's text is selected as a whole: the next character typed replaces it.
    pub find_selected: bool,
    /// The `[[` completion list while it is open (K2).
    pub completion: Option<super::complete::Popup>,
    /// The editor has been told how to ask for an embed's rows (`attach::after_update`).
    pub embeds: bool,
    last_click: Option<(u64, u16, u16, u8)>,
}

impl Open {
    pub fn new(note: &Note) -> Self {
        Self {
            id: note.id.clone(),
            title: note.title.clone(),
            editor: Editor::new(&note.content),
            saved_revision: 0,
            dirty_at: None,
            in_flight: None,
            find_selected: false,
            completion: None,
            embeds: false,
            last_click: None,
        }
    }

    /// The text differs from what the store has or is being sent.
    pub fn is_unsaved(&self) -> bool {
        let revision = self.editor.revision();
        revision != self.saved_revision && self.in_flight.map(|(_, sent)| sent) != Some(revision)
    }

    fn click_count(&mut self, now: u64, x: u16, y: u16) -> u8 {
        let count = match self.last_click {
            Some((at, last_x, last_y, count))
                if now.saturating_sub(at) <= MULTI_CLICK_MS && (last_x, last_y) == (x, y) =>
            {
                count % 3 + 1
            }
            _ => 1,
        };
        self.last_click = Some((now, x, y, count));
        count
    }
}

/// The desktop's names for the modes in `twozero.notes.modes`.
pub const fn mode_name(mode: Mode) -> &'static str {
    match mode {
        Mode::Live => "live",
        Mode::Source => "source",
        Mode::Reading => "read",
    }
}

fn mode_named(name: &str) -> Option<Mode> {
    [Mode::Live, Mode::Source, Mode::Reading].into_iter().find(|mode| mode_name(*mode) == name)
}

/// `twozero.notes.modes` as the app keeps it. Anything that is not a known mode is left out.
pub fn modes_from_setting(value: Option<&Value>) -> std::collections::HashMap<String, Mode> {
    let Some(Value::Object(entries)) = value else { return Default::default() };
    entries.iter().filter_map(|(id, name)| Some((id.clone(), mode_named(name.as_str()?)?))).collect()
}

/// The setting to store for the modes. Live preview is the default and is not written.
pub fn modes_to_setting(modes: &std::collections::HashMap<String, Mode>) -> Value {
    let mut ids: Vec<&String> = modes.keys().collect();
    ids.sort();
    Value::Object(ids.into_iter().map(|id| (id.clone(), Value::from(mode_name(modes[id])))).collect())
}

/// What else the pane shows besides the title and the text.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Chrome {
    /// The formatting toolbar (W8): on when asked for, never while reading.
    pub toolbar: bool,
    /// The find bar (E11), on the pane's last row.
    pub find: bool,
    /// The refine bar or the export prompt (phase 10), on the last row above the find bar.
    pub strip: bool,
}

pub fn chrome(app: &App) -> Chrome {
    let Some(open) = &app.note else { return Chrome::default() };
    Chrome {
        toolbar: app.toolbar && open.editor.mode() != Mode::Reading,
        find: open.editor.find_query().is_some(),
        strip: strip::wanted(app, open),
    }
}

/// Where the parts of the pane go.
pub struct Areas {
    pub toolbar: Option<Rect>,
    pub title: Rect,
    pub text: Rect,
    pub find: Option<Rect>,
    pub strip: Option<Rect>,
}

pub fn areas(area: Rect, chrome: Chrome) -> Areas {
    // mockup-pick (throwaway): the gallery may widen the text column.
    let columns = crate::mockup::hooks::text_columns(TEXT_COLUMNS);
    let padding = if area.width >= columns + 2 * SIDE_PADDING {
        (area.width - columns) / 2
    } else if area.width >= 40 {
        SIDE_PADDING
    } else {
        1.min(area.width / 2)
    };
    // The toolbar takes the pane's first row and the find bar its last, when there is room.
    let toolbar = (chrome.toolbar && area.height >= 6).then_some(Rect { height: 1, ..area });
    let find = (chrome.find && area.height >= 4).then(|| Rect { y: area.bottom() - 1, height: 1, ..area });
    let below = u16::from(find.is_some());
    let strip = (chrome.strip && area.height >= 4 + below).then(|| Rect {
        y: area.bottom() - 1 - below,
        height: 1,
        ..area
    });
    let top = u16::from(toolbar.is_some());
    let bottom = below + u16::from(strip.is_some());
    let area = Rect { y: area.y + top, height: area.height - top - bottom, ..area };
    let column = Rect { x: area.x + padding, width: area.width - 2 * padding, ..area };
    // A blank row above and below the title when there is room for them.
    let (title_row, text_row) = if area.height >= 8 { (1, 3) } else { (0, 1) };
    let text_row = text_row.min(area.height);
    Areas {
        toolbar,
        title: Rect {
            y: area.y + title_row.min(area.height.saturating_sub(1)),
            height: 1.min(area.height),
            ..column
        },
        text: Rect { y: area.y + text_row, height: area.height - text_row, ..column },
        find,
        strip,
    }
}

/// A face of the editor core as this theme shows it (E2, E3).
pub fn face_style(face: Face, theme: &Theme) -> Style {
    let mut style = Style::new().fg(theme.text).bg(theme.bg);
    if face.heading > 0 {
        // One font size in a terminal: bold, and a colour per level.
        style = style.add_modifier(Modifier::BOLD).fg(match face.heading {
            1 | 3 => theme.text,
            2 | 4 => theme.accent,
            _ => theme.muted,
        });
    }
    if face.has(Face::QUOTE) {
        style = style.fg(theme.muted);
    }
    if face.has(Face::CODE) {
        style = style.fg(theme.code).bg(theme.panel);
    }
    if face.has(Face::MATH) {
        style = style.fg(theme.code).add_modifier(Modifier::ITALIC);
    }
    if let Some(color) = face.color {
        style = style.fg(theme.rgb(color));
    }
    if face.has(Face::BOLD) {
        style = style.add_modifier(Modifier::BOLD);
    }
    if face.has(Face::ITALIC) {
        style = style.add_modifier(Modifier::ITALIC);
    }
    if face.has(Face::STRIKE) {
        style = style.add_modifier(Modifier::CROSSED_OUT);
    }
    if face.has(Face::HIGHLIGHT) {
        style = style.bg(theme.highlight);
    }
    if face.has(Face::LINK) {
        style = style.fg(theme.accent).add_modifier(Modifier::UNDERLINED);
    }
    if face.has(Face::MISSING) {
        // A link that leads nowhere: dimmed, still underlined (`.cm-wikilink-unresolved`).
        style = style.fg(theme.muted);
    }
    if face.has(Face::BADGE) {
        // The tag of an app link (K6): its app's colour, never underlined.
        style = style.add_modifier(Modifier::BOLD).remove_modifier(Modifier::UNDERLINED);
    }
    if face.has(Face::TAG) {
        // strata-editor's `.cm-tag` in the dark theme: `--tag-color` on `--tag-bg`.
        style = style.fg(theme.rgb((0x58, 0xa8, 0xb8))).bg(theme.rgb((0x1a, 0x30, 0x38)));
    }
    if face.has(Face::FOOTNOTE) {
        // `.cm-footnote-ref` / `-def`: `--syntax-footnote`, bold (no superscript in a cell).
        style = style.fg(theme.rgb((0x98, 0x88, 0xc8))).add_modifier(Modifier::BOLD);
    }
    if face.has(Face::CALLOUT) {
        // A callout's header: bold, in its type's colour (`face.color`, set above).
        style = style.add_modifier(Modifier::BOLD);
    }
    if face.has(Face::DONE) {
        style = style.fg(theme.muted).add_modifier(Modifier::CROSSED_OUT);
    }
    if face.has(Face::LIST_MARK | Face::RULE) {
        style = style.fg(theme.muted);
    }
    if face.has(Face::CHECKBOX) {
        style = style.fg(theme.accent).remove_modifier(Modifier::CROSSED_OUT);
    }
    if face.has(Face::COMMENT) {
        style = style.fg(theme.muted).add_modifier(Modifier::ITALIC);
    }
    if face.has(Face::MARK) {
        // Syntax is quiet next to the text it marks up, and never underlined or struck.
        style = style.fg(theme.muted).remove_modifier(Modifier::UNDERLINED | Modifier::CROSSED_OUT);
    }
    style
}

/// The column of the fold gutter (E12): two cells left of the text, when the pane leaves room.
fn gutter_x(area: Rect, text: Rect) -> Option<u16> {
    (text.x >= area.x + 2).then(|| text.x - 2)
}

/// Paints one row of the editor's view at `y`.
fn paint_row(buffer: &mut ratatui::buffer::Buffer, text: Rect, y: u16, row: &ViewRow, theme: &Theme) {
    let width = usize::from(text.width);
    let line = Rect { y, height: 1, ..text };
    let quiet = Style::new().fg(theme.muted).bg(theme.bg);
    if row.embed_row().is_some() {
        // Kept for the line's embed (M5): `attach::embed::paint` draws the picture on it.
        return;
    }
    if row.layout.table.is_some() {
        // A line of a table (E14): the grid, then the cells' text over it.
        let grid = row.layout.row_text(row.row);
        buffer.set_stringn(text.x, y, &grid, width, Style::new().fg(theme.border).bg(theme.bg));
    } else if row.is_virtual() && row.layout.rows[row.row].rule {
        // The rule under a first-level heading (E2).
        buffer.set_stringn(text.x, y, "─".repeat(width), width, Style::new().fg(theme.border).bg(theme.bg));
        return;
    }
    // The other virtual rows are a table's borders, or the block of a note embed (K8), which
    // brings its own text.
    let block = row.is_virtual() && row.layout.table.is_none();
    if row.is_virtual() && !block {
        return;
    }
    let fill = if block { Fill::None } else { row.layout.fill };
    match fill {
        Fill::Code => buffer.set_style(line, Style::new().fg(theme.code).bg(theme.panel)),
        Fill::Rule => {
            buffer.set_stringn(text.x, y, "─".repeat(width), width, quiet);
        }
        Fill::None => {}
    }
    if row.lead() > 0 && !block {
        buffer.set_stringn(text.x, y, &row.layout.lead_text, width, quiet);
    }
    if fill != Fill::Rule {
        for seg in row.segs() {
            let x = usize::from(seg.x);
            if x >= width {
                break;
            }
            buffer.set_stringn(text.x + seg.x, y, &seg.text, width - x, face_style(seg.face, theme));
        }
    }
    if let Some(badge) = &row.layout.badge
        && row.row == 0
    {
        // The language of a code block, at the right of its first line when the code leaves room.
        let label = fit(badge, 16);
        let cells = unicode_width::UnicodeWidthStr::width(label.as_str());
        if row.layout.row_width(0) + cells + 3 <= width {
            let x = text.x + (width - cells - 1) as u16;
            buffer.set_stringn(x, y, &label, cells, Style::new().fg(theme.muted).bg(theme.panel));
        }
    }
    if row.folded {
        // E12: `…` after a folded line (`.cm-foldPlaceholder`).
        let x = Editor::placeholder_x(&row.layout);
        if x < text.width {
            buffer.set_stringn(text.x + x, y, "…", 1, Style::new().fg(theme.muted).bg(theme.panel));
        }
    }
    let mut tint = |(from, to): (u16, u16), color| {
        let (from, to) = (from.min(text.width), to.min(text.width));
        buffer.set_style(Rect { x: text.x + from, y, width: to - from, height: 1 }, Style::new().bg(color));
    };
    for &cells in &row.matches {
        tint(cells, theme.find);
    }
    if let Some(cells) = row.selected {
        tint(cells, theme.selection);
    }
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    let base = Style::new().fg(theme.text).bg(theme.bg);
    frame.render_widget(Block::new().style(base), area);
    let focused = app.focus == NOTE;
    let Areas { toolbar: toolbar_row, title, text, find, strip: strip_row } = areas(area, chrome(app));
    // The lines a running refine is rewriting shimmer (E20).
    let (lit, now) = (app.note.as_ref().and_then(|open| refine::lit_lines(app, open)), app.now);
    let Some(open) = app.note.as_mut() else {
        if area.height > 0 {
            let middle = Rect { y: area.y + area.height / 2, height: 1, ..area };
            frame.render_widget(
                Line::styled(NO_FILE, base.fg(theme.muted)).alignment(Alignment::Center),
                middle,
            );
        }
        return;
    };
    if text.width >= 2 && text.height > 0 {
        open.editor.set_viewport(text.width, text.height);
        let view = open.editor.view();
        let buffer = frame.buffer_mut();
        for (y, row) in view.rows.iter().enumerate() {
            paint_row(buffer, text, text.y + y as u16, row, &theme);
            if let Some(folded) = row.fold
                && let Some(x) = gutter_x(area, text)
            {
                // E12: the fold gutter, left of the text (`foldGutter`'s `›` and `⌄`).
                let mark = if folded { "▸" } else { "▾" };
                buffer.set_stringn(x, text.y + y as u16, mark, 1, Style::new().fg(theme.muted).bg(theme.bg));
            }
            if lit.is_some_and(|(first, last)| (first..=last).contains(&row.line)) {
                strip::shimmer(buffer, text, text.y + y as u16, row, now, &theme);
            }
        }
        crate::attach::embed::paint(&mut app.attach, open, &view, buffer, text, &theme);
        if focused && let Some((x, y)) = view.cursor {
            frame.set_cursor_position((text.x + x, text.y + y));
            super::complete::render(app, frame, text, (text.x + x, text.y + y));
        }
    }
    super::title::render(app, frame, title);
    if let Some(row) = toolbar_row {
        toolbar::render(frame, row, &theme);
    }
    if let Some(row) = find {
        find_bar::render(app, frame, row);
    }
    if let Some(row) = strip_row {
        strip::render(app, frame, row);
    }
}

fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    let Areas { toolbar: toolbar_row, title, text, find, strip: strip_row } = areas(area, chrome(app));
    let now = app.now;
    let pressed = matches!(event.kind, MouseEventKind::Down(MouseButton::Left));
    let on = |row: Option<Rect>| row.is_some_and(|row| row.y == event.row);
    if pressed && let Some(commands) = super::complete::click(app, event.column, event.row) {
        return commands;
    }
    if let MouseEventKind::ScrollDown | MouseEventKind::ScrollUp = event.kind
        && let Some(commands) =
            super::complete::wheel(app, event.column, event.row, event.kind == MouseEventKind::ScrollDown)
    {
        return commands;
    }
    if pressed && on(toolbar_row) {
        return toolbar::click(app, event.column.saturating_sub(area.x));
    }
    if pressed && on(find) {
        return find_bar::click(app, event.column, find.unwrap_or_default());
    }
    if pressed && on(strip_row) {
        return strip::click(app, event.column, strip_row.unwrap_or_default());
    }
    if pressed && title.height > 0 && event.row == title.y && text.y > title.y {
        return super::title::click(app, event.column, title);
    }
    if text.width == 0 || text.height == 0 {
        return Vec::new();
    }
    let x = event.column.saturating_sub(text.x).min(text.width - 1);
    let y = i32::from(event.row) - i32::from(text.y);
    // M7: a press on an embed's picture opens the viewer; a right press copies the image.
    if let MouseEventKind::Down(button) = event.kind
        && (0..i32::from(text.height)).contains(&y)
        && let Some(commands) = crate::attach::embed::press(app, button, y as u16)
    {
        return commands;
    }
    let Some(open) = app.note.as_mut() else { return Vec::new() };
    if pressed && (0..i32::from(text.height)).contains(&y) {
        let row = y as u16;
        // E12: a click in the gutter folds or unfolds the line beside it; one on `…` unfolds.
        if gutter_x(area, text).is_some_and(|gutter| event.column == gutter) {
            if let Some(line) = open.editor.line_at_row(row) {
                open.editor.toggle_fold(line);
            }
            return Vec::new();
        }
        if event.column >= text.x && open.editor.unfold_at_cell(event.column - text.x, row) {
            return Vec::new();
        }
    }
    let action = match event.kind {
        MouseEventKind::Down(MouseButton::Left) => {
            let y = y.clamp(0, i32::from(text.height) - 1) as u16;
            let count = open.click_count(now, x, y);
            let extend = event.modifiers.contains(KeyModifiers::SHIFT);
            app.set_focus(NOTE);
            Action::Click { x, y, count, extend }
        }
        MouseEventKind::Down(MouseButton::Right) => {
            // E14: the menu of the cell under the pointer (rows, columns, alignment).
            let y = y.clamp(0, i32::from(text.height) - 1) as u16;
            let Some(menu) = open.editor.table_menu_at(x, y) else { return Vec::new() };
            app.set_focus(NOTE);
            crate::shell::menu::open(app, crate::shell::MenuKind::Table(menu), (event.column, event.row));
            return Vec::new();
        }
        MouseEventKind::Drag(MouseButton::Left) => Action::Drag { x, y },
        MouseEventKind::ScrollDown => Action::Scroll(WHEEL_ROWS),
        MouseEventKind::ScrollUp => Action::Scroll(-WHEEL_ROWS),
        _ => return Vec::new(),
    };
    app.edit(action)
}

/// Runs an entry of a cell's menu (E14) on the open note.
pub fn table_menu(app: &mut App, menu: &TableMenu, item: usize) -> Vec<Command> {
    let now = app.now;
    if let Some(open) = app.note.as_mut()
        && open.editor.table_menu_run(menu, item, now)
    {
        open.dirty_at = Some(now);
    }
    Vec::new()
}

/// What the note pane does with an edit before the editor sees it; `None` hands it on.
pub fn intercept(app: &mut App, action: &Action) -> Option<Vec<Command>> {
    let open = app.note.as_mut()?;
    match action {
        // E13: the title is the row above the first line; ↑ from there edits it.
        Action::Move(Motion::Up, false)
            if open.editor.mode() != Mode::Reading && open.editor.caret_on_first_row() =>
        {
            Some(super::title::rename(app))
        }
        _ => None,
    }
}

/// Called by `App` after every event: an editor resolves its links against the current
/// knowledge index (K1). Nothing happens when it already does.
pub fn index_changed(app: &mut App) {
    // Both panes of a split: the shell moves editors between them without telling anyone.
    for open in [&mut app.note, &mut app.shell.other].into_iter().flatten() {
        open.editor.set_index(app.index.clone(), &open.id);
    }
}

/// K3, K5: carries out what following a link asks for (`open` of `surface.ts`).
pub fn follow(app: &mut App, follow: Follow) -> Vec<Command> {
    match follow {
        Follow::Note { id, offset } => {
            // A link followed in the split pane opens its note there, and the main pane keeps
            // its tab (`heading-links.spec.ts`, last step: the split's `<select>` shows the
            // target, the main tab stays selected). The main pane's own note opens in the main
            // pane, as the split never shows it.
            let in_split = app.shell.in_split && app.shell.workspace.active.as_deref() != Some(id.as_str());
            let commands = if in_split {
                let mut commands = crate::shell::set_split(app, Some(id.clone()), None);
                commands.extend(crate::shell::focus_pane(app, true));
                commands
            } else {
                app.open_note(&id)
            };
            if let Some(open) = app.note.as_mut().filter(|open| open.id == id)
                && let Some(offset) = offset
            {
                // The index's offsets are bytes of the stored text; the editor counts chars.
                let at = open.editor.rope().try_byte_to_char(offset).unwrap_or(usize::MAX);
                open.editor.jump(at);
            }
            commands
        }
        Follow::Create { title } => {
            let mut commands = app.flush_draft();
            commands.push(Command::Store(StoreRequest::CreateTitled { title }));
            commands
        }
        Follow::External { url } => vec![Command::OpenUrl(url)],
        Follow::Error(message) => {
            app.notice = Some(message);
            Vec::new()
        }
        Follow::Nothing => Vec::new(),
    }
}

/// K7: a Linear issue was pasted as a link — its title is asked for.
pub fn pasted(app: &App, pasted: Option<PastedLink>) -> Vec<Command> {
    let Some(open) = &app.note else { return Vec::new() };
    match pasted {
        Some(PastedLink { link, linear: Some(issue) }) => {
            vec![Command::Sync(SyncRequest::LinearTitle { note: open.id.clone(), link, issue })]
        }
        _ => Vec::new(),
    }
}

/// K7: the title arrived. The link becomes `[WAB-217: title](url)` where it is now, if the note
/// it was pasted into is still the one open and still has it.
pub fn linear_title(app: &mut App, note: &str, link: &str, issue: &LinearIssueRef, title: &str) {
    let now = app.now;
    if let Some(open) = &mut app.note
        && open.id == note
        && open.editor.replace_link(link, &format_linear_issue_link(issue, Some(title)), now)
    {
        open.dirty_at = Some(now);
    }
}

/// What a fold key asks for (E12).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Fold {
    /// `foldCode`: fold at the caret.
    Here,
    /// `unfoldCode`: unfold at the caret.
    Open,
    /// `foldAll`.
    All,
    /// `unfoldAll`.
    OpenAll,
}

/// Runs a fold key on the open note.
pub fn fold(app: &mut App, which: Fold) -> Vec<Command> {
    if let Some(open) = app.note.as_mut() {
        let editor = &mut open.editor;
        match which {
            Fold::Here => editor.fold_at_caret(),
            Fold::Open => editor.unfold_at_caret(),
            Fold::All => editor.fold_all(),
            Fold::OpenAll => editor.unfold_all(),
        };
    }
    Vec::new()
}

/// K3: Alt-Enter follows the link under the caret.
pub fn follow_at_caret(app: &mut App) -> Vec<Command> {
    match app.note.as_ref().and_then(|open| open.editor.follow_at_caret()) {
        Some(found) => follow(app, found),
        None => Vec::new(),
    }
}

/// Typed text is one character; anything longer came from a paste.
fn text(app: &mut App, text: &str) -> Vec<Command> {
    let mut chars = text.chars();
    match (chars.next(), chars.next()) {
        (None, _) => Vec::new(),
        (Some(c), None) => app.edit(Action::Insert(c)),
        _ => app.edit(Action::Paste(text.to_owned())),
    }
}

/// Sets the open note's mode and keeps it for the note (`changeMode` in `NoteScreen.svelte`).
pub fn set_mode(app: &mut App, mode: Mode) -> Vec<Command> {
    let Some(open) = app.note.as_mut() else { return Vec::new() };
    if open.editor.mode() == mode {
        return Vec::new();
    }
    open.editor.set_mode(mode);
    if mode == Mode::Live {
        app.modes.remove(&open.id);
    } else {
        app.modes.insert(open.id.clone(), mode);
    }
    // The toolbar comes and goes with reading view, and the text area with it.
    app.sync_viewport();
    vec![Command::SaveSetting {
        key: raven_store::settings::keys::NOTES_MODES,
        value: modes_to_setting(&app.modes),
    }]
}
