//! Authored links (`/api/links`): the server's links between notes and handwritten notes, which
//! the graph draws in its "everything" scope. They are server data, asked for when the graph
//! needs them and the last answer is older than 30 s. The link picker that wrote them (H3) went
//! with the v2 redesign: hnotes are view only here (v2 §6).

use raven_net::remote::Link;

use crate::app::App;
use crate::event::Command;
use crate::remote_worker::{RemoteEvent, RemoteRequest};

#[derive(Debug, Default)]
pub struct State {
    /// Every link, for the graph (`useLinks`).
    pub all: Option<Vec<Link>>,
    /// The file rows the last update saw (their address): the graph is built again on a change.
    pub seen_files: usize,
    /// `GET /api/links` is on its way; when its last answer came.
    all_loading: bool,
    all_at: Option<u64>,
    pub all_error: bool,
}

/// How long a list of links is taken as current (the handwritten list's `staleTime`).
const STALE_MS: u64 = 30_000;

/// Asks for every link when there is no list yet or it is stale (the graph's "everything").
pub fn ensure_all(app: &mut App) -> Vec<Command> {
    let state = &app.links;
    let fresh = state.all_at.is_some_and(|at| app.now.saturating_sub(at) < STALE_MS);
    if state.all_loading || fresh || state.all_error {
        return Vec::new();
    }
    app.links.all_loading = true;
    vec![Command::Remote(RemoteRequest::Links)]
}

/// An answer about links. `None` when it is not one.
pub fn on_event(app: &mut App, event: &RemoteEvent) -> Option<Vec<Command>> {
    match event {
        RemoteEvent::Links(answer) => {
            app.links.all_loading = false;
            app.links.all_at = Some(app.now);
            app.links.all_error = answer.is_err();
            if let Ok(links) = answer {
                app.links.all = Some(links.clone());
                crate::graph::links_changed(app);
            }
            Some(Vec::new())
        }
        RemoteEvent::LinksFor { .. } | RemoteEvent::LinkCreated(_) | RemoteEvent::LinkDeleted { .. } => {
            Some(Vec::new())
        }
        _ => None,
    }
}
