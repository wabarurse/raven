//! ✦ refine as the app sees it (R1–R3, E20): the ported `RefineManager` and what the desktop's
//! `NoteScreen.svelte` and `refine.svelte.ts` do around it — start a refine of the note or the
//! highlighted lines, put the result into the note as one edit, revert it, say when a refine
//! finished on a note that is not on screen.
//!
//! Nothing here touches the network or the key file: a run is a [`Command::Refine`] for the
//! refine thread, and what it finds comes back as an [`Event::Refine`](crate::event::Event).
//! Offsets are chars, as everywhere in the editor (the desktop's are UTF-16 units; they never
//! leave the app either).

use std::collections::HashMap;

use raven_core::editor::Mode;
use raven_core::refine::{
    ModelStatus, REFINE_MIN_SELECTION, RefineManager, RefineRange, RefineState, is_refine_busy, starts_block,
};
use raven_net::refine::{MODEL_NAME, Usage};
use raven_store::Secret;

use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;
use crate::refine_worker::{RefineEvent, RefineRequest};
use crate::screens::{self, NOTE};
use crate::shell::toast;

/// `startRefine`'s two refusals, word for word.
pub const WRITE_FIRST: &str = "write something first — refine organizes the text already in the note.";
pub const HIGHLIGHT_MORE: &str =
    "highlight a sentence or more — a few words give the model too little to work with.";
/// The shimmer moves this often (E20: 10 Hz).
pub const SHIMMER_STEP_MS: u64 = 100;
/// One sweep of the shimmer across the text (`refine-skeleton 1.4s linear infinite`).
pub const SHIMMER_SWEEP_MS: u64 = 1400;

/// What the runtime found at launch.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Setup {
    /// A key is stored, or the environment supplies one.
    pub has_key: bool,
    /// `ANTHROPIC_API_KEY` supplies it: it is used for this run and never stored.
    pub from_env: bool,
}

pub struct State {
    pub manager: RefineManager,
    pub key_from_env: bool,
    /// What the refine that is in each note cost (the desktop logs this line; here it is shown).
    usage: HashMap<String, Usage>,
    /// The note each run works on.
    runs: HashMap<u64, String>,
    /// Each job's phase as last seen, to tell when one finishes off screen.
    phases: HashMap<String, &'static str>,
    seen_revision: u64,
    /// The shimmer step the last frame was asked for.
    shimmer_step: u64,
}

impl Default for State {
    fn default() -> Self {
        Self {
            manager: RefineManager::new(MODEL_NAME),
            key_from_env: false,
            usage: HashMap::new(),
            runs: HashMap::new(),
            phases: HashMap::new(),
            seen_revision: 0,
            shimmer_step: 0,
        }
    }
}

impl State {
    /// What the refine in this note cost, once it is in.
    pub fn usage(&self, note_id: &str) -> Option<Usage> {
        self.usage.get(note_id).copied()
    }
}

/// `checkModel` at startup: whether a key is there.
pub fn start(app: &mut App, setup: Setup) {
    app.refine.key_from_env = setup.from_env;
    app.refine.manager.check_model(Ok(setup.has_key));
}

fn phase_name(state: &RefineState) -> &'static str {
    match state {
        RefineState::Queued => "queued",
        RefineState::Loading { .. } => "loading",
        RefineState::Refining => "refining",
        RefineState::Review { .. } => "review",
        RefineState::Applied { .. } => "applied",
        RefineState::Error { .. } => "error",
    }
}

/// Whether a pane shows this note.
fn shown(app: &App, id: &str) -> bool {
    let here = |open: &Option<screens::note::Open>| open.as_ref().is_some_and(|open| open.id == id);
    here(&app.note) || here(&app.shell.other)
}

/// The main pane's note: what the desktop calls the selected one.
fn selected(app: &App) -> Option<&str> {
    let open = if app.shell.in_split { &app.shell.other } else { &app.note };
    open.as_ref().map(|open| open.id.as_str())
}

/// Runs `f` with the pane showing `id` as `App::note`. The pane without the keyboard has no
/// autosave timer, so what `f` changed there is sent to the store at once.
fn in_pane<T>(
    app: &mut App,
    id: &str,
    commands: &mut Vec<Command>,
    f: impl FnOnce(&mut App) -> T,
) -> Option<T> {
    if app.note.as_ref().is_some_and(|open| open.id == id) {
        return Some(f(app));
    }
    if app.shell.other.as_ref().is_some_and(|open| open.id == id) {
        std::mem::swap(&mut app.note, &mut app.shell.other);
        let out = f(app);
        commands.extend(app.flush_draft());
        std::mem::swap(&mut app.note, &mut app.shell.other);
        return Some(out);
    }
    None
}

/// Takes a job off the list; a run in flight is cancelled.
pub fn dismiss(app: &mut App, id: &str) -> Vec<Command> {
    app.refine.usage.remove(id);
    match app.refine.manager.dismiss(id) {
        Some(run) => vec![Command::Refine(RefineRequest::Cancel(run))],
        None => Vec::new(),
    }
}

/// `startRefine`: ✦ on the open note. A running refine is cancelled; a finished one is
/// refined again. Highlighted text refines on its own, grown to whole lines so a half
/// sentence never goes to the model; otherwise the whole note.
pub fn refine_note(app: &mut App) -> Vec<Command> {
    let Some(id) = app.note.as_ref().map(|open| open.id.clone()) else { return Vec::new() };
    let mut commands = Vec::new();
    if let Some(job) = app.refine.manager.job(&id) {
        let again = matches!(job.state, RefineState::Applied { .. });
        commands.extend(dismiss(app, &id));
        if !again {
            return commands;
        }
    }
    commands.extend(app.flush_draft());
    let Some(open) = app.note.as_ref() else { return commands };
    let editor = &open.editor;
    let selection = editor.selection();
    let range = (!selection.is_empty()).then(|| editor.whole_lines(selection.from(), selection.to()));
    let source = match range {
        Some((from, to)) => editor.text_of(from, to),
        None => editor.text(),
    };
    let title = open.title.clone();
    let reading = editor.mode() == Mode::Reading;
    if source.trim().is_empty() {
        toast::error(app, WRITE_FIRST);
        return commands;
    }
    if range.is_some() && source.trim().encode_utf16().count() < REFINE_MIN_SELECTION {
        toast::error(app, HIGHLIGHT_MORE);
        return commands;
    }
    if reading {
        commands.extend(screens::note::set_mode(app, Mode::Live));
    }
    let range = range.map(|(from, to)| RefineRange { from, to });
    app.refine.manager.refine(&id, &source, &title, range);
    commands
}

/// `applyRefined`: a finished refine goes straight into the note — one undoable edit; revert
/// puts `before` back. A refine whose range no longer fits the note waits, as on the desktop.
fn apply(app: &mut App, id: &str, commands: &mut Vec<Command>) {
    let Some(job) = app.refine.manager.job(id) else { return };
    let RefineState::Review { output, .. } = &job.state else { return };
    let (output, range) = (output.clone(), job.range);
    let now = app.now;
    let applied = in_pane(app, id, commands, |app| {
        let open = app.note.as_mut()?;
        let editor = &mut open.editor;
        let len = editor.len_chars();
        let (from, to) = range.map_or((0, len), |range| (range.from, range.to));
        if to > len || from > to {
            return None;
        }
        let before = editor.text_of(from, to);
        // A refined selection that starts or ends mid-line needs its own lines, or it joins
        // the text around it.
        let lead = from > 0 && editor.text_of(from - 1, from) != "\n" && starts_block(&output);
        let tail = to < len && editor.text_of(to, to + 1) != "\n";
        let insert = if range.is_some() {
            format!("{}{}{}", if lead { "\n" } else { "" }, output.trim_end(), if tail { "\n" } else { "" })
        } else {
            output
        };
        editor.replace_range(from, to, &insert, now);
        open.dirty_at = Some(now);
        Some((before, RefineRange { from, to: from + insert.chars().count() }))
    });
    if let Some(Some((before, range))) = applied {
        app.refine.manager.applied(id, &before, range);
    }
}

/// `revertRefined`: a whole-note refine reverts the whole note (anything typed since goes
/// too); a selection reverts just that. Then the bar goes.
pub fn revert(app: &mut App, id: &str) -> Vec<Command> {
    let Some(job) = app.refine.manager.job(id) else { return Vec::new() };
    let RefineState::Applied { before, range, .. } = &job.state else { return Vec::new() };
    let (before, range, whole) = (before.clone(), *range, job.range.is_none());
    let now = app.now;
    let mut commands = Vec::new();
    let reverted = in_pane(app, id, &mut commands, |app| {
        let Some(open) = app.note.as_mut() else { return };
        let len = open.editor.len_chars();
        let (from, to) = if whole { (0, len) } else { (range.from, range.to) };
        if open.editor.replace_range(from, to, &before, now) {
            open.dirty_at = Some(now);
        }
    });
    if reverted.is_none() {
        return commands;
    }
    commands.extend(dismiss(app, id));
    commands
}

/// The open note's job is dismissed: a running refine is cancelled, a bar is closed.
pub fn dismiss_open(app: &mut App) -> Vec<Command> {
    match app.note.as_ref().map(|open| open.id.clone()) {
        Some(id) => dismiss(app, &id),
        None => Vec::new(),
    }
}

pub fn revert_open(app: &mut App) -> Vec<Command> {
    match app.note.as_ref().map(|open| open.id.clone()) {
        Some(id) => revert(app, &id),
        None => Vec::new(),
    }
}

/// Settings → refine, "save": the key goes to the key file, then it is checked.
pub fn save_key(key: Secret) -> Vec<Command> {
    if key.is_empty() { Vec::new() } else { vec![Command::Refine(RefineRequest::SaveKey(key))] }
}

/// News from the refine thread and the key file.
pub fn on_event(app: &mut App, event: RefineEvent) -> Vec<Command> {
    let state = &mut app.refine;
    match event {
        RefineEvent::Progress { run, progress, text } => state.manager.load_progress(run, progress, &text),
        RefineEvent::Loaded { run, result } => {
            if result.is_err() {
                state.runs.remove(&run);
            }
            state.manager.loaded(run, result);
        }
        RefineEvent::Finished { run, result, usage } => {
            if let Some(note) = state.runs.remove(&run)
                && result.is_ok()
                && state.manager.job(&note).is_some()
            {
                state.usage.insert(note, usage);
            }
            state.manager.finished(run, result);
        }
        // `saveRefineApiKey`: stored, then checked (the manager's install) so the status says
        // whether it works.
        RefineEvent::KeySaved(Ok(())) => {
            if let Some(work) = state.manager.install() {
                return vec![Command::Refine(RefineRequest::Run(work))];
            }
        }
        RefineEvent::KeySaved(Err(error)) => {
            toast::error(app, &format!("the anthropic api key was not stored: {error}"));
        }
        RefineEvent::KeyRemoved(Ok(())) => {
            let cancelled = state.manager.remove();
            state.usage.clear();
            return cancelled.into_iter().map(|run| Command::Refine(RefineRequest::Cancel(run))).collect();
        }
        RefineEvent::KeyRemoved(Err(error)) => {
            toast::error(app, &format!("the anthropic api key was not removed: {error}"));
        }
    }
    Vec::new()
}

/// `startRefineServices`: says when a refine finished (or failed) on a note that is not the
/// one on screen.
fn track(app: &mut App) {
    let on_screen = if app.full_screen.is_none() { selected(app).map(str::to_owned) } else { None };
    let mut said = Vec::new();
    let state = &mut app.refine;
    for job in state.manager.jobs() {
        let phase = phase_name(&job.state);
        let before = state.phases.insert(job.note_id.clone(), phase);
        if before == Some(phase) || !matches!(phase, "review" | "error") {
            continue;
        }
        if on_screen.as_deref() == Some(job.note_id.as_str()) {
            continue;
        }
        let title = if job.title.is_empty() { "untitled" } else { job.title.as_str() };
        said.push(if phase == "review" {
            (true, format!("refined “{title}” — it’s in the note"))
        } else {
            (false, format!("refine of “{title}” failed"))
        });
    }
    let jobs = &state.manager;
    state.phases.retain(|id, _| jobs.job(id).is_some());
    for (ok, text) in said {
        if ok { toast::success(app, &text) } else { toast::error(app, &text) }
    }
}

/// A pane shows a note whose refine is still working: its text shimmers.
fn shimmering(app: &App) -> bool {
    if app.full_screen.is_some() {
        return false;
    }
    let busy = |open: &Option<screens::note::Open>| {
        open.as_ref().is_some_and(|open| is_refine_busy(app.refine.manager.job(&open.id)))
    };
    busy(&app.note) || busy(&app.shell.other)
}

/// The end of every `App::update` — the desktop's `$effect` over the jobs: a finished refine
/// goes into its note when a pane shows it, a "refined" bar goes when its note is left, the
/// next queued refine starts, and the shimmer asks for its frames.
pub fn after_update(app: &mut App, commands: &mut Vec<Command>) {
    let revision = app.refine.manager.revision();
    if app.refine.manager.jobs().is_empty() && app.refine.seen_revision == revision {
        return;
    }
    let mut extra = Vec::new();
    track(app);
    let jobs: Vec<(String, &'static str)> =
        app.refine.manager.jobs().iter().map(|job| (job.note_id.clone(), phase_name(&job.state))).collect();
    for (id, phase) in jobs {
        match phase {
            "review" => apply(app, &id, &mut extra),
            // The refined · revert bar belongs to the moment: it goes once you leave the note.
            "applied" if !shown(app, &id) => extra.extend(dismiss(app, &id)),
            _ => {}
        }
    }
    track(app);
    while let Some(work) = app.refine.manager.start_next() {
        if let Some(note) = &work.note_id {
            app.refine.runs.insert(work.run, note.clone());
        }
        extra.push(Command::Refine(RefineRequest::Run(work)));
    }
    if app.refine.manager.revision() != app.refine.seen_revision {
        app.refine.seen_revision = app.refine.manager.revision();
        // The bar takes a row of the pane, or gives it back.
        app.sync_viewport();
        app.request_draw();
    }
    if shimmering(app) {
        let step = app.now / SHIMMER_STEP_MS;
        if step != app.refine.shimmer_step {
            app.refine.shimmer_step = step;
            app.request_draw();
        }
    }
    if !extra.is_empty() {
        let at = commands.iter().position(|command| *command == Command::Quit).unwrap_or(commands.len());
        commands.splice(at..at, extra);
    }
}

/// When the shimmer next moves, while something shimmers.
pub fn next_deadline(app: &App) -> Option<u64> {
    shimmering(app).then(|| (app.now / SHIMMER_STEP_MS + 1) * SHIMMER_STEP_MS)
}

/// The keys of the refine bar apply while the note with the keyboard has a job.
pub fn key_context(app: &App) -> Option<Context> {
    let open = app.note.as_ref()?;
    (app.focus == NOTE && app.refine.manager.job(&open.id).is_some()).then_some(Context::Refine)
}

/// The lines of this note that shimmer: the range being refined, or the whole note.
pub fn lit_lines(app: &App, open: &screens::note::Open) -> Option<(usize, usize)> {
    let job = app.refine.manager.job(&open.id)?;
    if !is_refine_busy(Some(job)) {
        return None;
    }
    Some(match job.range {
        Some(range) => (open.editor.line_of(range.from), open.editor.line_of(range.to)),
        None => (0, usize::MAX),
    })
}

/// The mark on the tab of a note with a refine: one while it works ("refining"), another once
/// it is done ("refined") — the desktop tells the two apart by a twinkle.
pub const TAB_BUSY: &str = "✦";
pub const TAB_DONE: &str = "✧";

pub fn tab_mark(app: &App, id: &str) -> Option<&'static str> {
    let job = app.refine.manager.job(id)?;
    Some(if is_refine_busy(Some(job)) { TAB_BUSY } else { TAB_DONE })
}

/// Settings → refine: the status line, and whether it is an error.
pub fn status_line(app: &App) -> (String, bool) {
    let name = app.refine.manager.name();
    match app.refine.manager.model() {
        ModelStatus::Checking => ("checking…".to_owned(), false),
        ModelStatus::Missing => ("no api key yet".to_owned(), false),
        ModelStatus::Installing { text, .. } => (text.clone(), false),
        ModelStatus::Ready => (format!("ready · {name} through your api key"), false),
        ModelStatus::Error { message } => (format!("could not use that key: {message}"), true),
    }
}
