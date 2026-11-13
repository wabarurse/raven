//! Phase 9's hooks into the app: answers from the remote thread go to the part of the app they
//! belong to, the timers of its polling join the app's deadline, and the end of every update
//! lets each part ask for what it needs.

use crate::app::App;
use crate::event::Command;
use crate::remote_worker::RemoteEvent;
use crate::{connections, hnotes, links, share};

/// An answer from the remote thread.
pub fn on_event(app: &mut App, event: RemoteEvent) -> Vec<Command> {
    hnotes::on_event(app, &event)
        .or_else(|| links::on_event(app, &event))
        .or_else(|| connections::on_event(app, &event))
        .unwrap_or_default()
}

/// The terminal window got the focus back.
pub fn focus_gained(app: &mut App) -> Vec<Command> {
    hnotes::focus_gained(app)
}

/// The end of every update.
pub fn after_update(app: &mut App, commands: &mut Vec<Command>) {
    // The graph's "everything" scope shows handwritten notes and authored links.
    if crate::graph::is_shown(app)
        && app.graph.settings.scope == raven_core::graph::Scope::All
        && !app.quitting
    {
        let mut wanted = links::ensure_all(app);
        if app.hnotes.error.is_none() {
            wanted.extend(hnotes::ensure_list(app));
        }
        let at = commands.iter().position(|command| *command == Command::Quit).unwrap_or(commands.len());
        commands.splice(at..at, wanted);
    }
    let files = std::sync::Arc::as_ptr(&app.attach.files) as *const () as usize;
    if files != app.links.seen_files {
        app.links.seen_files = files;
        crate::graph::files_changed(app);
    }
    hnotes::after_update(app, commands);
    connections::after_update(app, commands);
    links::after_update(app);
    share::after_update(app);
}

/// The next poll that is due, if any is planned.
pub fn next_deadline(app: &App) -> Option<u64> {
    [hnotes::next_deadline(app), connections::next_deadline(app)].into_iter().flatten().min()
}
