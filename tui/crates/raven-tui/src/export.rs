//! "export pdf…" as the app sees it (P2): the path prompt that stands in for the desktop's
//! save dialog, and what the export thread reports back. `exportPdf` in `NoteScreen.svelte`
//! saves the note first and exports the text the editor holds; so does this.
//!
//! The prompt is drawn on the note pane's bar row (`screens::strip`) and is a screen of its own
//! for the focus and its keys, like the find bar.

use raven_core::export::sanitize_file_name;

use crate::app::App;
use crate::event::Command;
use crate::export_worker::{ExportEvent, ExportRequest, IndexRef};
use crate::screens::{EXPORT_PROMPT, NOTE};
use crate::shell::toast;

/// The desktop's two toasts.
pub const EXPORTED: &str = "note exported as pdf";
pub const FAILED: &str = "failed to export pdf";
/// What is said when there is no desktop app to print with.
pub const SAVED_HTML_OPENED: &str = "saved as html — print it to pdf from the browser";
pub const SAVED_HTML: &str = "saved as html — open it in a browser to print a pdf";

/// The path prompt.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Prompt {
    /// The note being exported.
    pub note_id: String,
    pub path: String,
    /// The path is selected whole: typing replaces it.
    pub selected: bool,
    /// A file is already at this path: Enter on the same path writes over it.
    pub exists: Option<String>,
}

#[derive(Default)]
pub struct State {
    pub prompt: Option<Prompt>,
    /// The folder a new export is offered in (the runtime sets it; the last one used after that).
    pub dir: String,
    /// The note whose export is under way.
    pub exporting: Option<String>,
}

fn join(dir: &str, file: &str) -> String {
    if dir.is_empty() { file.to_owned() } else { format!("{}/{file}", dir.trim_end_matches('/')) }
}

/// "export pdf…": saves the note, then asks where the PDF goes — `<title>.pdf`, as the
/// desktop's save dialog offers it.
pub fn open_prompt(app: &mut App) -> Vec<Command> {
    let Some(open) = &app.note else { return Vec::new() };
    let (note_id, file) = (open.id.clone(), format!("{}.pdf", sanitize_file_name(&open.title)));
    let commands = app.flush_draft();
    app.export.prompt =
        Some(Prompt { note_id, path: join(&app.export.dir, &file), selected: true, exists: None });
    app.sync_viewport();
    app.set_focus(EXPORT_PROMPT);
    commands
}

pub fn cancel(app: &mut App) -> Vec<Command> {
    close(app);
    Vec::new()
}

fn close(app: &mut App) {
    if app.export.prompt.take().is_none() {
        return;
    }
    if app.focus == EXPORT_PROMPT {
        app.focus = NOTE;
    }
    app.sync_viewport();
}

/// Enter: the note goes to the export thread with the path as typed.
pub fn confirm(app: &mut App) -> Vec<Command> {
    let Some(prompt) = app.export.prompt.clone() else { return Vec::new() };
    let path = prompt.path.trim().to_owned();
    if path.is_empty() {
        return Vec::new();
    }
    let mut commands = app.flush_draft();
    let Some(open) = app.note.as_ref().filter(|open| open.id == prompt.note_id) else {
        close(app);
        return commands;
    };
    let request = ExportRequest {
        id: open.id.clone(),
        title: open.title.clone(),
        content: open.editor.text().into(),
        index: IndexRef(app.index.clone()),
        replace: prompt.exists.as_deref() == Some(path.as_str()),
        path: path.clone(),
    };
    // The next export is offered in the same folder.
    if let Some((dir, _)) = path.rsplit_once('/') {
        app.export.dir = if dir.is_empty() { "/".to_owned() } else { dir.to_owned() };
    }
    app.export.exporting = Some(request.id.clone());
    close(app);
    commands.push(Command::Export(request));
    commands
}

/// Backspace: the selected path goes as a whole, otherwise the last character.
pub fn erase(app: &mut App) -> Vec<Command> {
    if let Some(prompt) = &mut app.export.prompt {
        if std::mem::take(&mut prompt.selected) {
            prompt.path.clear();
        } else {
            prompt.path.pop();
        }
    }
    Vec::new()
}

/// Typed or pasted text goes into the path.
pub fn type_text(app: &mut App, text: &str) -> Vec<Command> {
    let typed: String = text.chars().filter(|c| !c.is_control()).collect();
    if let Some(prompt) = &mut app.export.prompt
        && !typed.is_empty()
    {
        if std::mem::take(&mut prompt.selected) {
            prompt.path.clear();
        }
        prompt.path.push_str(&typed);
    }
    Vec::new()
}

/// What became of an export.
pub fn on_event(app: &mut App, event: ExportEvent) -> Vec<Command> {
    app.export.exporting = None;
    match event {
        ExportEvent::Pdf { .. } => toast::success(app, EXPORTED),
        ExportEvent::Html { opened, .. } => {
            toast::info(app, if opened { SAVED_HTML_OPENED } else { SAVED_HTML });
        }
        ExportEvent::Exists { request, path } => {
            // Ask again, on the note it was asked for; Enter on the same path replaces the file.
            if app.note.as_ref().is_some_and(|open| open.id == request.id) && !crate::shell::viewer_open(app)
            {
                app.export.prompt = Some(Prompt {
                    note_id: request.id,
                    path: request.path.clone(),
                    selected: false,
                    exists: Some(request.path),
                });
                app.set_focus(EXPORT_PROMPT);
            } else {
                let name =
                    path.file_name().map(|name| name.to_string_lossy().into_owned()).unwrap_or_default();
                toast::error(app, &format!("{FAILED}: {name} already exists"));
            }
        }
        ExportEvent::Failed(error) => toast::error(app, &format!("{FAILED}: {error}")),
    }
    app.sync_viewport();
    Vec::new()
}

/// The end of every `App::update`: the prompt has the keyboard or it is closed, and it stays
/// with the note it was opened on.
pub fn after_update(app: &mut App) {
    let Some(prompt) = &app.export.prompt else { return };
    let on_its_note = app.note.as_ref().is_some_and(|open| open.id == prompt.note_id);
    if app.focus != EXPORT_PROMPT || !on_its_note {
        let focus = app.focus;
        close(app);
        if focus != EXPORT_PROMPT {
            app.focus = focus;
        }
        app.request_draw();
    }
}
