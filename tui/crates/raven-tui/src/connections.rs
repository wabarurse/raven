//! Connected apps (C4) and Google connect (C5): the "connections" section of settings, as
//! `SettingsScreen.svelte` runs it.
//!
//! The list is asked for when settings opens (`useConnections` mounts with the screen). "connect"
//! asks the server for Google's consent address (with the api token — a browser could not send
//! it) and opens it in the system browser; that press is the only thing that ever opens it.
//! From then on the list is asked for every 2 s until a Google row is there, for at most the
//! 5 minutes the server's OAuth state lives (`connectionsPollInterval`). The desktop's deep link
//! back into the app (`twozero://connected/google`) belongs to the desktop's URL scheme; here
//! the user comes back to the terminal and the polling has already seen the row (plan S14).
//!
//! Polling is tied to the settings screen, as the desktop's `wait` is component state: closing
//! settings stops it, and nothing is asked while settings is closed.

use raven_net::remote::{Connection, connections_poll_interval, has_connection};

use crate::app::App;
use crate::event::Command;
use crate::remote_worker::{RemoteError, RemoteEvent, RemoteRequest};
use crate::screens::SETTINGS;
use crate::shell::toast;

pub const GOOGLE: &str = "google";
pub const WAITING: &str = "waiting for you to finish signing in with google in your browser…";
pub const LOAD_FAILED: &str = "could not load connections.";
pub const TOKEN_REJECTED: &str = "api token rejected · check the api token below";
pub const START_FAILED: &str = "could not start google sign-in: ";

#[derive(Debug, Default)]
pub struct State {
    /// The last list the server sent.
    pub rows: Option<Vec<Connection>>,
    /// Why the last request for the list failed.
    pub error: Option<RemoteError>,
    /// A request for the list is on its way.
    pub loading: bool,
    /// "connect" was pressed: the application waited for and when (the app's clock).
    pub wait: Option<(String, u64)>,
    /// When the list is asked for again while waiting.
    next_poll: Option<u64>,
}

impl State {
    /// The Google row, once there is one.
    pub fn google(&self) -> Option<&Connection> {
        self.rows.as_ref()?.iter().find(|row| row.application == GOOGLE)
    }

    pub fn waiting(&self) -> bool {
        self.wait.is_some() && self.google().is_none()
    }

    /// The sentence under the error, as `errorMessage` words it.
    pub fn error_text(&self) -> Option<String> {
        self.error.as_ref().map(|error| {
            if error.token_rejected {
                "api token rejected · check settings".to_owned()
            } else {
                error.message.clone()
            }
        })
    }
}

fn shown(app: &App) -> bool {
    app.full_screen == Some(SETTINGS)
}

/// Asks for the list (settings opened, "try again", a disconnect landed).
pub fn refetch(app: &mut App) -> Vec<Command> {
    if app.connections.loading {
        return Vec::new();
    }
    app.connections.loading = true;
    vec![Command::Remote(RemoteRequest::Connections)]
}

/// "connect": waits for Google's row and asks for the consent address to open.
pub fn connect_google(app: &mut App) -> Vec<Command> {
    app.connections.wait = Some((GOOGLE.to_owned(), app.now));
    app.connections.next_poll = Some(app.now + raven_net::remote::CONNECT_POLL_INTERVAL_MS);
    vec![Command::Remote(RemoteRequest::GoogleStart)]
}

/// "disconnect": the Google row goes.
pub fn disconnect(app: &mut App) -> Vec<Command> {
    match app.connections.google().map(|row| row.id.clone()) {
        Some(id) => vec![Command::Remote(RemoteRequest::DeleteConnection { id })],
        None => Vec::new(),
    }
}

/// Schedules the next poll from the latest list.
fn schedule(app: &mut App) {
    let state = &mut app.connections;
    let wait = state.wait.as_ref().map(|(application, at)| (application.as_str(), *at));
    state.next_poll =
        connections_poll_interval(wait, state.rows.as_deref(), app.now).map(|delay| app.now + delay);
    // Stop waiting once the row is there (so a later disconnect does not start polling again),
    // or once the server's OAuth state would have expired.
    if state.next_poll.is_none() {
        state.wait = None;
    }
}

/// An answer from the remote thread about connections. `None` when it is not one.
pub fn on_event(app: &mut App, event: &RemoteEvent) -> Option<Vec<Command>> {
    match event {
        RemoteEvent::Connections(answer) => {
            app.connections.loading = false;
            match answer {
                Ok(rows) => {
                    app.connections.rows = Some(rows.clone());
                    app.connections.error = None;
                }
                Err(error) => app.connections.error = Some(error.clone()),
            }
            if app.connections.wait.is_some() {
                schedule(app);
            }
            Some(Vec::new())
        }
        RemoteEvent::GoogleStarted(answer) => Some(match answer {
            // The press on "connect" asked for this address; it is opened once, now.
            Ok(url) if shown(app) && app.connections.wait.is_some() => vec![Command::OpenUrl(url.clone())],
            Ok(_) => Vec::new(),
            Err(error) => {
                app.connections.wait = None;
                app.connections.next_poll = None;
                let text = if error.token_rejected {
                    TOKEN_REJECTED.to_owned()
                } else {
                    format!("{START_FAILED}{}", error.message)
                };
                toast::error(app, &text);
                Vec::new()
            }
        }),
        RemoteEvent::ConnectionDeleted { answer, .. } => {
            if let Err(error) = answer {
                toast::error(app, &error.message);
            }
            Some(refetch(app))
        }
        _ => None,
    }
}

/// The end of every update: a poll that is due goes out while settings is open; closing
/// settings ends the wait.
pub fn after_update(app: &mut App, commands: &mut Vec<Command>) {
    if !shown(app) {
        app.connections.wait = None;
        app.connections.next_poll = None;
        return;
    }
    if let Some((_, started)) = &app.connections.wait
        && app.now.saturating_sub(*started) >= raven_net::remote::CONNECT_POLL_TIMEOUT_MS
    {
        app.connections.wait = None;
        app.connections.next_poll = None;
    }
    if app.connections.next_poll.is_some_and(|at| at <= app.now) && !app.connections.loading {
        app.connections.next_poll = None;
        commands.extend(refetch(app));
    }
}

/// When the next poll is due, while one is planned.
pub fn next_deadline(app: &App) -> Option<u64> {
    if !shown(app) {
        return None;
    }
    let state = &app.connections;
    let timeout = state.wait.as_ref().map(|(_, at)| at + raven_net::remote::CONNECT_POLL_TIMEOUT_MS);
    [state.next_poll, timeout].into_iter().flatten().min()
}

/// Whether Google is connected, as the list last said.
pub fn google_connected(app: &App) -> bool {
    has_connection(app.connections.rows.as_deref(), GOOGLE)
}
