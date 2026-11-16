//! The UI thread's side of sync: the status the pill shows, the timers that decide when a run
//! starts, and which server and token this device uses. No IO here — a run is a
//! [`Command::Sync`] for the worker (`sync_worker.rs`), and what it reports comes back as
//! [`SyncEvent`]s.
//!
//! The pill's wording and timing are `shared/ui/src/components/SyncStatus.svelte`.

use raven_net::{ErrorKind, Scheduler, Status, StatusStore};
use raven_store::Secret;

use crate::app::App;
use crate::event::{Command, StoreRequest, SyncEvent, SyncRequest};

/// A transient state (pending, pushing, pulling) shows only once it has lasted this long, so
/// an autosave does not flip the pill through three labels. Idle and error show at once.
pub const TRANSIENT_MS: u64 = 500;
/// How often an app that does not sync (another raven-tui holds the sync lock) reads what the
/// syncing one last reported.
pub const FOLLOW_MS: u64 = 2_000;

/// What the runtime found at launch.
#[derive(Clone, Debug, Default)]
pub struct Setup {
    /// The server in use.
    pub server: String,
    /// The server without `server_url`: what an empty one means.
    pub default_server: String,
    /// `RAVEN_TEST_API_URL` pins the server; settings.toml cannot change it.
    pub pinned: bool,
    /// `IS_DEV=true`: the dev database is open, so the production server cannot be chosen.
    pub dev: bool,
    pub token: Secret,
    /// `RAVEN_API_TOKEN` supplied the token; it is never written and settings.toml cannot change it.
    pub token_from_env: bool,
    /// Milliseconds since the Unix epoch at the app clock's zero.
    pub wall_base: u64,
}

pub struct SyncState {
    /// Off until [`SyncState::start`]: nothing is scheduled and nothing is sent.
    pub enabled: bool,
    pub status: StatusStore,
    pub scheduler: Scheduler,
    /// The status the pill shows, which trails `status` for transient states.
    shown: Status,
    transient_at: Option<u64>,
    pub server: String,
    pub default_server: String,
    pub pinned: bool,
    pub dev: bool,
    /// The token in use: the stored one, or the environment's.
    pub token: Secret,
    pub token_from_env: bool,
    /// Something changed while a run was in flight (the server, the token): one more follows it.
    again: bool,
    wall_base: u64,
    /// Another raven-tui syncs this data dir: the pill shows what it reported.
    pub follower: bool,
    /// When a follower reads the leader's status file again ([`FOLLOW_MS`] after the last).
    follow_at: Option<u64>,
}

impl Default for SyncState {
    fn default() -> Self {
        let status = StatusStore::new();
        Self {
            enabled: false,
            shown: status.status(),
            status,
            scheduler: Scheduler::default(),
            transient_at: None,
            server: String::new(),
            default_server: String::new(),
            pinned: false,
            dev: false,
            token: Secret::default(),
            token_from_env: false,
            again: false,
            follower: false,
            follow_at: None,
            wall_base: 0,
        }
    }
}

/// "2m ago", as the desktop rounds it.
pub fn ago(synced_at: u64, now: u64) -> String {
    let seconds = (now.saturating_sub(synced_at) + 500) / 1000;
    if seconds < 60 {
        return "just now".to_owned();
    }
    let minutes = (seconds + 30) / 60;
    if minutes < 60 {
        return format!("{minutes}m ago");
    }
    let hours = (minutes + 30) / 60;
    if hours < 24 { format!("{hours}h ago") } else { format!("{}d ago", (hours + 12) / 24) }
}

impl SyncState {
    /// Takes the launch configuration and starts the periodic runs: one now, one every 30 s.
    pub fn start(&mut self, setup: Setup, now: u64) -> Vec<Command> {
        self.server = setup.server;
        self.default_server = setup.default_server;
        self.pinned = setup.pinned;
        self.dev = setup.dev;
        self.token = setup.token;
        self.token_from_env = setup.token_from_env;
        self.wall_base = setup.wall_base;
        self.enabled = true;
        if self.scheduler.start(now) { vec![Command::Sync(SyncRequest::Run)] } else { Vec::new() }
    }

    fn wall(&self, now: u64) -> u64 {
        self.wall_base + now
    }

    /// The pill is spinning: selecting it does nothing until the run ends.
    pub fn busy(&self) -> bool {
        matches!(self.shown, Status::Pulling | Status::Pushing)
    }

    pub fn shown(&self) -> Status {
        self.shown
    }

    /// The pill's text at `now` (the app clock).
    pub fn label(&self, now: u64) -> String {
        if self.busy() {
            return match self.status.progress() {
                Some(progress) if progress.total > 0 => {
                    format!("syncing… {}/{}", progress.done, progress.total)
                }
                _ => "syncing…".to_owned(),
            };
        }
        match self.shown {
            // A rejected token is a settings problem, not a connectivity one.
            Status::Error if self.status.error() == Some(ErrorKind::Token) => {
                "api token rejected · check settings".to_owned()
            }
            Status::Error => "saved locally · retry sync".to_owned(),
            Status::Pending => "waiting to sync".to_owned(),
            _ => match self.status.last_synced_at() {
                Some(at) => format!("synced · {}", ago(at, self.wall(now))),
                None => "synced".to_owned(),
            },
        }
    }

    /// The pill's text: [`Self::label`], said to come from the other raven-tui that syncs.
    pub fn pill(&self, now: u64) -> String {
        let label = self.label(now);
        if self.follower { format!("{label} (other raven-tui)") } else { label }
    }

    fn set_status(&mut self, status: Status, kind: Option<ErrorKind>, now: u64) {
        if !self.status.set(status, kind) {
            return;
        }
        if matches!(status, Status::Idle | Status::Error) {
            self.shown = status;
            self.transient_at = None;
        } else {
            self.transient_at = Some(now + TRANSIENT_MS);
        }
    }

    /// Asks for a run now (the pill, F5, a saved token). One in flight serves the request.
    pub fn sync_now(&mut self) -> Vec<Command> {
        if self.enabled && self.scheduler.sync_now() {
            vec![Command::Sync(SyncRequest::Run)]
        } else {
            Vec::new()
        }
    }

    /// Asks for a run with what just changed (the server, the token). One in flight was sent
    /// with the old value, so another follows it.
    pub fn sync_again(&mut self) -> Vec<Command> {
        let commands = self.sync_now();
        self.again = self.enabled && commands.is_empty();
        commands
    }

    /// The run that was asked for has ended; starts the one that was waiting for it, if any.
    fn finished(&mut self) -> Vec<Command> {
        self.scheduler.finished();
        if std::mem::take(&mut self.again) { self.sync_now() } else { Vec::new() }
    }

    /// A note was written on this device (`kickPush`): a push follows 1.5 s after the last one.
    pub fn local_write(&mut self, now: u64) {
        // Another raven-tui syncs: ask it to push (its store thread watches the file).
        if self.follower
            && let Some(path) = kick_path()
        {
            let _ = raven_store::fsx::write_owner_only(&path, format!("{now}\n").as_bytes());
        }
        if self.enabled && self.scheduler.kick_push(now) {
            self.set_status(Status::Pending, None, now);
        }
    }

    pub fn next_deadline(&self) -> Option<u64> {
        let timers = if self.enabled { self.scheduler.next_deadline() } else { None };
        [timers, self.transient_at, self.follow_at].into_iter().flatten().min()
    }

    /// Fires what is due. Returns whether anything changed, and the run to start if one is due.
    pub fn tick(&mut self, now: u64) -> (bool, Vec<Command>) {
        let mut changed = false;
        if self.transient_at.is_some_and(|at| at <= now) {
            self.transient_at = None;
            changed = self.shown != self.status.status();
            self.shown = self.status.status();
        }
        // A follower reads the leader's status file again soon: what it reports changes between
        // this app's own 30 s runs (a run is only that read here).
        if self.follow_at.is_some_and(|at| at <= now) {
            self.follow_at = None;
            let commands = self.sync_now();
            if !commands.is_empty() {
                return (true, commands);
            }
        }
        let due = self.enabled && self.scheduler.next_deadline().is_some_and(|at| at <= now);
        if due && self.scheduler.tick(now) {
            return (true, vec![Command::Sync(SyncRequest::Run)]);
        }
        // The interval came round: "2m ago" is read again even when a run is still going.
        (changed || due, Vec::new())
    }

    /// Points this device at `server` from the next run on, and starts one.
    pub fn set_server(&mut self, server: &str) -> Vec<Command> {
        server.clone_into(&mut self.server);
        let mut commands = vec![Command::Sync(SyncRequest::SetServer(server.to_owned()))];
        commands.extend(self.sync_again());
        commands
    }
}

/// Applies what the worker (or the token store) reported.
/// `locks/sync-kick`: a follower touches it after a local write; the leader's store thread sees
/// the change and the leader pushes (set by the runtime; tests without it never kick).
static KICK: std::sync::OnceLock<std::path::PathBuf> = std::sync::OnceLock::new();

pub fn set_kick_path(path: std::path::PathBuf) {
    let _ = KICK.set(path);
}

pub fn kick_path() -> Option<std::path::PathBuf> {
    KICK.get().cloned()
}

pub fn on_event(app: &mut App, event: SyncEvent) -> Vec<Command> {
    let now = app.now;
    match event {
        SyncEvent::Status(status, kind) => {
            // Only the app that syncs reports a status: this one leads now.
            app.sync.follower = false;
            app.sync.follow_at = None;
            app.sync.set_status(status, kind, now);
        }
        SyncEvent::Progress(progress) => {
            app.sync.status.set_progress(progress);
        }
        SyncEvent::Synced => {
            let at = app.sync.wall(now);
            app.sync.status.mark_synced(at);
        }
        SyncEvent::RemoteChanged => return vec![Command::Store(StoreRequest::Load)],
        SyncEvent::Finished => return app.sync.finished(),
        SyncEvent::Shared(shared) => {
            app.sync.follower = true;
            app.sync.follow_at = Some(now + FOLLOW_MS);
            app.sync.set_status(shared.status, shared.kind, now);
            if let Some(at) = shared.synced_at {
                app.sync.status.mark_synced(at);
            }
            // What it pulled is in the database already; the store thread sees it.
            return Vec::new();
        }
    }
    Vec::new()
}

#[cfg(test)]
mod tests {
    use raven_net::Progress;

    use super::*;

    const MINUTE: u64 = 60_000;

    #[test]
    fn ago_rounds_as_the_desktop_pill_does() {
        for (elapsed, text) in [
            (0, "just now"),
            (59_499, "just now"),
            (59_500, "1m ago"),
            (89_000, "1m ago"),
            (90_000, "2m ago"),
            (59 * MINUTE, "59m ago"),
            (60 * MINUTE, "1h ago"),
            (23 * 60 * MINUTE, "23h ago"),
            (24 * 60 * MINUTE, "1d ago"),
            (72 * 60 * MINUTE, "3d ago"),
        ] {
            assert_eq!(ago(1_000_000, 1_000_000 + elapsed), text, "{elapsed} ms");
        }
        assert_eq!(ago(2_000, 1_000), "just now", "a clock that went backwards");
    }

    #[test]
    fn the_labels_are_the_desktop_pills() {
        let source = include_str!("../../../../shared/ui/src/components/SyncStatus.svelte");
        let mut sync = SyncState::default();
        assert_eq!(sync.label(0), "waiting to sync", "the state at launch");
        sync.set_status(Status::Error, Some(ErrorKind::Token), 0);
        assert_eq!(sync.label(0), "api token rejected · check settings");
        sync.set_status(Status::Error, Some(ErrorKind::Other), 0);
        assert_eq!(sync.label(0), "saved locally · retry sync");
        sync.set_status(Status::Idle, None, 0);
        assert_eq!(sync.label(0), "synced");
        sync.status.mark_synced(sync.wall(0));
        assert_eq!(sync.label(0), "synced · just now");
        assert_eq!(sync.label(5 * MINUTE), "synced · 5m ago");
        for label in [
            "waiting to sync",
            "api token rejected · check settings",
            "saved locally · retry sync",
            "syncing…",
            "'synced'",
        ] {
            assert!(source.contains(label), "{label:?} is no longer the desktop's wording");
        }
        assert!(source.contains(&format!("const TRANSIENT_MS = {TRANSIENT_MS}")), "the delay drifted");
    }

    #[test]
    fn a_transient_state_shows_only_after_it_has_lasted_and_a_settled_one_at_once() {
        let mut sync = SyncState::default();
        sync.set_status(Status::Idle, None, 0);
        // An autosave: pending → pushing → idle inside half a second never shows.
        sync.set_status(Status::Pending, None, 1000);
        sync.set_status(Status::Pushing, None, 1200);
        assert_eq!(sync.label(1200), "synced");
        assert_eq!(sync.next_deadline(), Some(1700));
        sync.set_status(Status::Idle, None, 1400);
        assert_eq!(sync.next_deadline(), None);
        assert_eq!(sync.label(1400), "synced");
        // A pull that takes a while does, with its counter.
        sync.set_status(Status::Pulling, None, 2000);
        assert_eq!(sync.tick(2499), (false, Vec::new()));
        assert_eq!(sync.tick(2500), (true, Vec::new()));
        assert!(sync.busy());
        assert_eq!(sync.label(2500), "syncing…");
        sync.status.set_progress(Some(Progress { done: 24, total: 126 }));
        assert_eq!(sync.label(2500), "syncing… 24/126");
        sync.set_status(Status::Error, None, 2600);
        assert!(!sync.busy(), "an error shows at once");
    }

    /// An app that does not sync reads the syncing one's status again every 2 s, not every 30 s
    /// (a follower that read "waiting" before the leader's first run ended stayed on it).
    #[test]
    fn a_follower_reads_the_leaders_status_again_soon() {
        let mut sync = SyncState::default();
        assert_eq!(sync.start(Setup::default(), 100), [Command::Sync(SyncRequest::Run)]);
        sync.scheduler.finished();
        sync.follower = true;
        sync.follow_at = Some(100 + FOLLOW_MS);
        assert_eq!(sync.next_deadline(), Some(100 + FOLLOW_MS));
        assert_eq!(sync.tick(100 + FOLLOW_MS), (true, vec![Command::Sync(SyncRequest::Run)]));
        assert_eq!(sync.follow_at, None, "the next read is set when the status comes back");
    }

    #[test]
    fn nothing_is_scheduled_or_sent_until_sync_is_started() {
        let mut sync = SyncState::default();
        assert!(sync.sync_now().is_empty());
        sync.local_write(10);
        assert_eq!(sync.next_deadline(), None);
        assert_eq!(sync.start(Setup::default(), 100), [Command::Sync(SyncRequest::Run)]);
        assert_eq!(sync.next_deadline(), Some(30_100));
        assert!(sync.sync_now().is_empty(), "the launch run serves a second request");
        sync.scheduler.finished();
        sync.local_write(200);
        // The status at launch is already "pending": nothing to delay, only the debounced push.
        assert_eq!(sync.next_deadline(), Some(1700));
        assert_eq!(sync.tick(1699), (false, Vec::new()));
        assert_eq!(sync.tick(1700), (true, vec![Command::Sync(SyncRequest::Run)]), "the debounced push");
    }
}
