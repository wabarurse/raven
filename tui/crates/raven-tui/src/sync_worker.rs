//! The sync thread: the only place the app talks to the server. It owns its own connection to
//! the database file (SQLite's WAL lets it write next to the store thread) and a small tokio
//! runtime, serves one request at a time — the engine's single flight — and reports through
//! the event channel. The UI thread never waits on the network.

use std::path::PathBuf;
use std::sync::Arc;
use std::thread::JoinHandle;

use crossbeam_channel::{Receiver, Sender};
use raven_core::time::iso_from_millis;
use raven_net::api::{REQUEST_TIMEOUT, encode_uri_component};
use raven_net::{ApiClient, Engine, ErrorKind, HttpClient, Method, Observer, Policy, Progress, Status};
use raven_store::{BlobDir, Secret, Store};
use tokio::sync::Notify;

use crate::event::{Event, SyncEvent, SyncRequest};

/// Hands what the engine reports to the UI thread.
struct Forward<'a>(&'a mut dyn FnMut(SyncEvent));

impl Observer for Forward<'_> {
    fn set_status(&mut self, status: Status, kind: Option<ErrorKind>) {
        (self.0)(SyncEvent::Status(status, kind));
    }
    fn set_progress(&mut self, progress: Option<Progress>) {
        (self.0)(SyncEvent::Progress(progress));
    }
    fn mark_synced(&mut self, _at: u64) {
        (self.0)(SyncEvent::Synced);
    }
    fn remote_changed(&mut self) {
        (self.0)(SyncEvent::RemoteChanged);
    }
}

fn wall_millis() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as i64)
}

/// `testServer` of `SettingsScreen.svelte`: `/health` is public; "changes since now" proves the
/// token as typed (saved or not) without downloading a note. The sentences are the desktop's.
pub async fn test_connection(http: &HttpClient, server: &str, token: &Secret) -> (String, bool) {
    const UNREACHABLE: &str = "could not reach that server.";
    let health = match http.request(Method::GET, &format!("{server}/health")) {
        Ok(request) => request.timeout(REQUEST_TIMEOUT).send().await,
        Err(_) => return (UNREACHABLE.to_owned(), true),
    };
    let health = match health {
        Ok(response) => response.status(),
        Err(_) => return (UNREACHABLE.to_owned(), true),
    };
    if !health.is_success() {
        return (format!("the server answered {}.", health.as_u16()), true);
    }
    let since = encode_uri_component(&iso_from_millis(wall_millis()));
    let Ok(mut probe) = http.request(Method::GET, &format!("{server}/api/sync/pull?since={since}")) else {
        return (UNREACHABLE.to_owned(), true);
    };
    probe = probe.timeout(REQUEST_TIMEOUT);
    if !token.is_empty() {
        probe = probe.header("Authorization", format!("Bearer {}", token.expose()));
    }
    let typed = !token.is_empty();
    match probe.send().await.map(|response| response.status()) {
        Err(_) => (UNREACHABLE.to_owned(), true),
        Ok(status) if status.is_success() => {
            let text = if typed {
                "connected — the server accepted the api token."
            } else {
                "connected — the server answered without an api token."
            };
            (text.to_owned(), false)
        }
        Ok(status) if status.as_u16() == 401 => {
            let text = if typed {
                "the server rejected this api token."
            } else {
                "this server requires an api token."
            };
            (text.to_owned(), true)
        }
        Ok(status) => (format!("the sync api answered {}.", status.as_u16()), true),
    }
}

/// Carries out one request, reporting through `emit`.
pub async fn handle(
    engine: &Engine,
    store: &mut Store,
    request: SyncRequest,
    emit: &mut dyn FnMut(SyncEvent),
) {
    match request {
        SyncRequest::Run => {
            // The outcome is in the status the engine reported; local changes stay queued.
            let _ = engine.sync_now(store, &mut Forward(emit)).await;
            emit(SyncEvent::Finished);
        }
        SyncRequest::SetServer(server) => engine.api().set_base(&server),
        SyncRequest::SetToken(token) => engine.api().set_token(token),
    }
}

/// What the thread needs to build its engine. It is built there, not on the UI thread: reading
/// the system's trust store for TLS takes longer than the first frame may wait.
pub struct Launch {
    pub db_path: PathBuf,
    pub blobs_dir: PathBuf,
    pub policy: Policy,
    pub server: String,
    pub token: Secret,
    /// The sync leader's lock and what it last reported (`DataDir::sync_lock_path`,
    /// `sync_status_path`): with several raven-tui apps on one data dir only the one holding
    /// the lock talks to the server; the others show what it reported. `None`: always sync.
    pub leader: Option<(PathBuf, PathBuf)>,
}

/// What the sync leader last reported, as the other apps read it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Shared {
    pub status: Status,
    pub kind: Option<ErrorKind>,
    pub synced_at: Option<u64>,
}

impl Shared {
    fn to_json(self) -> String {
        let status = match self.status {
            Status::Idle | Status::Pulling | Status::Pushing => "idle",
            Status::Pending => "pending",
            Status::Error => "error",
        };
        let kind = match self.kind {
            Some(ErrorKind::Token) => "\"token\"",
            Some(ErrorKind::Other) => "\"other\"",
            None => "null",
        };
        let synced = self.synced_at.map_or("null".to_owned(), |at| at.to_string());
        format!(
            "{{\"status\":\"{status}\",\"error\":{kind},\"syncedAt\":{synced},\"pid\":{}}}\n",
            std::process::id()
        )
    }

    fn from_json(text: &str) -> Option<Self> {
        let value: serde_json::Value = serde_json::from_str(text).ok()?;
        let status = match value.get("status")?.as_str()? {
            "idle" => Status::Idle,
            "error" => Status::Error,
            _ => Status::Pending,
        };
        let kind = match value.get("error").and_then(serde_json::Value::as_str) {
            Some("token") => Some(ErrorKind::Token),
            Some(_) => Some(ErrorKind::Other),
            None => None,
        };
        Some(Self { status, kind, synced_at: value.get("syncedAt").and_then(serde_json::Value::as_u64) })
    }
}

/// The running thread. [`Worker::stop`] ends it without waiting for the network.
pub struct Worker {
    thread: JoinHandle<()>,
    cancel: Arc<Notify>,
}

impl Worker {
    /// Ends the thread and waits for it, so its database connection is closed before the
    /// process leaves. A run in flight is dropped at the request it is waiting on — the same
    /// as the connection failing there: every local step of the engine is one transaction,
    /// and what was not acknowledged stays queued. The caller drops its request sender first.
    pub fn stop(self) {
        self.cancel.notify_one();
        let _ = self.thread.join();
    }
}

/// Starts the thread. It ends when the request sender is dropped, or at [`Worker::stop`].
///
/// The database is opened on the first request, which the app sends only after the store
/// thread has answered once — so the two never run the schema migrations side by side.
pub fn spawn(launch: Launch, requests: Receiver<SyncRequest>, events: Sender<Event>) -> Worker {
    let cancel = Arc::new(Notify::new());
    let stop = Arc::clone(&cancel);
    let thread = std::thread::Builder::new()
        .name("sync".to_owned())
        .spawn(move || {
            let emit = |event: SyncEvent| drop(events.send(Event::Sync(event)));
            let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().ok();
            let engine = HttpClient::new(launch.policy).ok().map(|http| {
                Engine::new(
                    ApiClient::new(http, &launch.server, launch.token),
                    BlobDir::new(launch.blobs_dir),
                )
            });
            let mut store: Option<Store> = None;
            // The leader's lock once this app has it; kept until the thread ends.
            let mut leader: Option<raven_store::locks::FileLock> = None;
            let mut reported = Shared { status: Status::Pending, kind: None, synced_at: None };
            for request in requests {
                if store.is_none() {
                    store = Store::open(&launch.db_path).ok();
                }
                if let (SyncRequest::Run, Some((lock, status_file))) = (&request, &launch.leader) {
                    if leader.is_none() {
                        leader = raven_store::locks::try_lock(lock).ok().flatten();
                    }
                    if leader.is_none() {
                        // Another raven-tui syncs: show what it last said.
                        let shared = std::fs::read_to_string(status_file)
                            .ok()
                            .and_then(|text| Shared::from_json(&text))
                            .unwrap_or(Shared { status: Status::Pending, kind: None, synced_at: None });
                        emit(SyncEvent::Shared(shared));
                        emit(SyncEvent::Finished);
                        continue;
                    }
                }
                let status_file = launch.leader.as_ref().map(|(_, file)| file.clone());
                let mut emit = |event: SyncEvent| {
                    match &event {
                        SyncEvent::Status(status, kind)
                            if matches!(status, Status::Idle | Status::Error | Status::Pending) =>
                        {
                            reported.status = *status;
                            reported.kind = *kind;
                        }
                        SyncEvent::Synced => reported.synced_at = Some(wall_millis().max(0) as u64),
                        SyncEvent::Finished => {
                            if let Some(file) = &status_file {
                                let _ =
                                    raven_store::fsx::write_owner_only(file, reported.to_json().as_bytes());
                            }
                        }
                        _ => {}
                    }
                    emit(event);
                };
                match (&runtime, &engine, store.as_mut()) {
                    (Some(runtime), Some(engine), Some(store)) => {
                        let stopped = runtime.block_on(async {
                            tokio::select! {
                                () = handle(engine, store, request, &mut emit) => false,
                                () = stop.notified() => true,
                            }
                        });
                        if stopped {
                            break;
                        }
                    }
                    // No client or no database: the store thread reports the database; here
                    // every run fails and the notes stay local.
                    _ => match request {
                        SyncRequest::Run => {
                            emit(SyncEvent::Status(Status::Error, Some(ErrorKind::Other)));
                            emit(SyncEvent::Finished);
                        }
                        SyncRequest::SetServer(_) | SyncRequest::SetToken(_) => {}
                    },
                }
            }
            // The connection closes before the thread ends; a name lookup still running on
            // the runtime's blocking pool is not waited for.
            drop(store);
            if let Some(runtime) = runtime {
                runtime.shutdown_background();
            }
        })
        .expect("the sync thread starts");
    Worker { thread, cancel }
}
