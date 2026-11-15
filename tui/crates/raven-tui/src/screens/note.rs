//! The note pane: one note on the editor core, in live preview, source or reading mode (W6,
//! E1–E3). The core decides what each row holds (`raven_core::editor::layout`); this file turns
//! faces into colours and paints rows and the find bar (E11).
//! The title is shown above the text; renaming and tabs come in later phases.

use crossterm::event::{KeyModifiers, MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Alignment, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::text::Line;
use ratatui::widgets::Block;
use raven_core::Note;
use raven_core::editor::{Action, Editor, Face, Fill, Follow, Mode, TableMenu, ViewRow};
use serde_json::Value;

use super::{NOTE, ScreenSpec, find_bar, fit, strip};
use crate::app::App;
use crate::event::{Command, StoreRequest};
use crate::keymap::Context;
use crate::refine;
use crate::theme::Theme;

pub const SCREEN: ScreenSpec = ScreenSpec { id: NOTE, context: Some(Context::Editor), render, mouse, text };

pub const NO_FILE: &str = "no file is open";
/// The desktop's text column is 700 px wide with at least 32 px either side; in cells.
const TEXT_COLUMNS: u16 = 88;
const SIDE_PADDING: u16 = 4;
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
    /// The cell a right click was on (E14): `:table {action}` acts on it (the menu went with
    /// the page shell, v2 V3).
    pub table_menu: Option<TableMenu>,
    /// Undo steps the history held when the note was opened: `:q!` / `ZQ` undo back to here.
    pub opened_depth: usize,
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
            table_menu: None,
            opened_depth: 0,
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
    /// The find bar (E11), on the pane's last row.
    pub find: bool,
    /// The refine bar or the export prompt (phase 10), on the last row above the find bar.
    pub strip: bool,
}

pub fn chrome(app: &App) -> Chrome {
    let Some(open) = &app.note else { return Chrome::default() };
    Chrome { find: open.editor.find_query().is_some(), strip: strip::wanted(app, open) }
}

/// Where the parts of the pane go.
pub struct Areas {
    pub title: Rect,
    pub text: Rect,
    pub find: Option<Rect>,
    pub strip: Option<Rect>,
}

pub fn areas(area: Rect, chrome: Chrome) -> Areas {
    let padding = if area.width >= TEXT_COLUMNS + 2 * SIDE_PADDING {
        (area.width - TEXT_COLUMNS) / 2
    } else if area.width >= 40 {
        SIDE_PADDING
    } else {
        1.min(area.width / 2)
    };
    // The find bar takes the pane's last row, when there is room.
    let find = (chrome.find && area.height >= 4).then(|| Rect { y: area.bottom() - 1, height: 1, ..area });
    let below = u16::from(find.is_some());
    let strip = (chrome.strip && area.height >= 4 + below).then(|| Rect {
        y: area.bottom() - 1 - below,
        height: 1,
        ..area
    });
    let top = 0;
    let bottom = below + u16::from(strip.is_some());
    let area = Rect { y: area.y + top, height: area.height - top - bottom, ..area };
    let column = Rect { x: area.x + padding, width: area.width - 2 * padding, ..area };
    // A blank row above and below the title when there is room for them.
    let (title_row, text_row) = if area.height >= 8 { (1, 3) } else { (0, 1) };
    let text_row = text_row.min(area.height);
    Areas {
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

/// Where line numbers go: right-aligned in the margin, a cell clear of the fold gutter.
fn number_gutter(area: Rect, text: Rect) -> Option<(u16, u16)> {
    let room = text.x.saturating_sub(area.x).saturating_sub(3);
    (room >= 2).then(|| {
        let width = room.min(5);
        (text.x - 3 - width, width)
    })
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
    let Areas { title, text, find, strip: strip_row } = areas(area, chrome(app));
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
    let numbers = (app.vim.numbers, app.vim.relative, {
        let at = app.vim.engine.cursor_offset(&open.editor);
        open.editor.rope().char_to_line(at.min(open.editor.len_chars()))
    });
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
            if numbers.0
                && row.row == 0
                && !row.is_virtual()
                && let Some((x, width)) = number_gutter(area, text)
            {
                // `:set nu` / `rnu` (v2 V5): in the margin left of the text.
                let shown = if numbers.1 && row.line != numbers.2 {
                    row.line.abs_diff(numbers.2)
                } else {
                    row.line + 1
                };
                let label = format!("{shown:>width$}", width = usize::from(width));
                let style = if row.line == numbers.2 {
                    Style::new().fg(theme.text)
                } else {
                    Style::new().fg(theme.muted)
                };
                buffer.set_stringn(x, text.y + y as u16, &label, usize::from(width), style.bg(theme.bg));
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
    if let Some(row) = find {
        find_bar::render(app, frame, row);
    }
    if let Some(row) = strip_row {
        strip::render(app, frame, row);
    }
}

fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    let Areas { title, text, find, strip: strip_row } = areas(area, chrome(app));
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
    match event.kind {
        MouseEventKind::Down(MouseButton::Left) => {
            // v2 V5: the cursor goes there; a double press selects a word, a triple the line,
            // both in Visual mode; a link on a rendered line is followed, `☐` ticked.
            let y = y.clamp(0, i32::from(text.height) - 1) as u16;
            let count = open.click_count(now, x, y);
            let extend = event.modifiers.contains(KeyModifiers::SHIFT);
            app.set_focus(NOTE);
            let before = app.note.as_ref().map(|open| open.id.clone());
            let commands = app.edit(Action::Click { x, y, count, extend });
            // A followed link has put another note in the editor: its cursor is set already.
            if app.note.as_ref().map(|open| open.id.clone()) == before {
                crate::vim_editor::press(app, if extend { 2 } else { count });
            }
            commands
        }
        MouseEventKind::Down(MouseButton::Right) => {
            // E14: the cell's operations (rows, columns, alignment) as `:table {action}`; the
            // cursor goes into the cell.
            let y = y.clamp(0, i32::from(text.height) - 1) as u16;
            let Some(menu) = open.editor.table_menu_at(x, y) else { return Vec::new() };
            open.table_menu = Some(menu);
            app.set_focus(NOTE);
            crate::vim_editor::press(app, 1);
            crate::shell::row::open_with(app, crate::shell::row::Kind::Command, "table ")
        }
        MouseEventKind::Drag(MouseButton::Left) => {
            let commands = app.edit(Action::Drag { x, y });
            crate::vim_editor::drag(app);
            commands
        }
        MouseEventKind::ScrollDown | MouseEventKind::ScrollUp => {
            crate::vim_editor::wheel(app, event.kind == MouseEventKind::ScrollDown);
            Vec::new()
        }
        _ => Vec::new(),
    }
}

/// Enter on a line holding an embed or an attachment link: the attachment opens (V6's
/// `attach::enter_line`: the viewer, or Quick Look per D7). `None` when the line holds none, so
/// the editor follows a note link or moves on.
pub fn enter_attachment(app: &mut App, line: &str) -> Option<Vec<Command>> {
    crate::attach::enter_line(app, line)
}

/// Runs an entry of a cell's menu (E14) on the open note.
pub fn table_menu(app: &mut App, menu: &TableMenu, item: usize) -> Vec<Command> {
    let now = app.now;
    if let Some(open) = app.note.as_mut() {
        // The operations work on the grid's cells (v2 V5 shows the table as source while the
        // cursor is in it).
        open.editor.set_cell_editing(true);
        if open.editor.table_menu_run(menu, item, now) {
            open.dirty_at = Some(now);
        }
        open.editor.set_cell_editing(false);
    }
    Vec::new()
}

/// The operations of the table cell the cursor is in (E14), `None` outside a table.
pub fn table_menu_at_cursor(app: &mut App) -> Option<TableMenu> {
    let open = app.note.as_mut()?;
    open.editor.set_cursor_at(None);
    open.editor.set_cell_editing(true);
    let menu = open.editor.view().cursor.and_then(|(x, y)| open.editor.table_menu_at(x, y));
    open.editor.set_cell_editing(false);
    menu
}

/// Called by `App` after every event: an editor resolves its links against the current
/// knowledge index (K1). Nothing happens when it already does.
pub fn index_changed(app: &mut App) {
    if let Some(open) = &mut app.note {
        open.editor.set_index(app.index.clone(), &open.id);
    }
}

/// K3, K5: carries out what following a link asks for (`open` of `surface.ts`).
pub fn follow(app: &mut App, follow: Follow) -> Vec<Command> {
    match follow {
        Follow::Note { id, offset } => {
            // The editor page shows the linked note in place (V5 records the jump).
            let commands = app.open_note(&id);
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

/// A paste (keys go to the vim engine, `vim_editor::on_key`): in Insert mode it is typed text,
/// in Normal mode it goes in after the cursor.
fn text(app: &mut App, text: &str) -> Vec<Command> {
    if text.is_empty() {
        return Vec::new();
    }
    crate::vim_editor::paste(app, text)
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
        key: raven_store::state::keys::NOTES_MODES,
        value: modes_to_setting(&app.modes),
    }]
}
