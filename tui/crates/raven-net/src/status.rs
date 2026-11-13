//! The coarse sync status behind the pill — a port of
//! `shared/notesEngine/src/sync/statusStore.ts`: idle / pulling / pushing / pending / error,
//! why the last run failed, how far a pull has got, and when the last good run finished.

/// What the engine reports as it runs. [`StatusStore`] is one; the sync worker's forwards each
/// call to the UI thread, which applies it to the app's own store.
pub trait Observer {
    fn set_status(&mut self, status: Status, kind: Option<ErrorKind>);
    fn set_progress(&mut self, progress: Option<Progress>);
    /// A run finished without error at `at` (milliseconds since the Unix epoch).
    fn mark_synced(&mut self, at: u64);
    /// Rows or blobs changed underneath the UI (`notifyRemoteChange`): reload what is shown.
    fn remote_changed(&mut self) {}
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Status {
    Idle,
    Pulling,
    Pushing,
    /// Nothing has synced yet, or local changes wait for the next push. The state at launch.
    #[default]
    Pending,
    Error,
}

/// Why the last run ended in [`Status::Error`]: the server rejected the API token (401 — fix it
/// in settings, retrying will not help) or anything else (offline, 5xx — the next run retries).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ErrorKind {
    Token,
    Other,
}

/// Items applied / items this pull knows about.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Progress {
    pub done: usize,
    pub total: usize,
}

/// The wording every sync pill shows for an error, or `None` when there is none.
pub fn error_label(kind: Option<ErrorKind>) -> Option<&'static str> {
    match kind {
        Some(ErrorKind::Token) => Some("api token rejected"),
        Some(ErrorKind::Other) => Some("sync failed"),
        None => None,
    }
}

type Listener = Box<dyn FnMut() + Send>;

#[derive(Default)]
pub struct StatusStore {
    status: Status,
    error_kind: Option<ErrorKind>,
    progress: Option<Progress>,
    last_synced_at: Option<u64>,
    listeners: Vec<(u64, Listener)>,
    next_listener: u64,
}

impl std::fmt::Debug for StatusStore {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("StatusStore")
            .field("status", &self.status)
            .field("error_kind", &self.error_kind)
            .field("progress", &self.progress)
            .field("last_synced_at", &self.last_synced_at)
            .finish_non_exhaustive()
    }
}

impl StatusStore {
    pub fn new() -> Self {
        Self::default()
    }

    fn notify(&mut self) {
        for (_, listener) in &mut self.listeners {
            listener();
        }
    }

    /// Sets the status. Returns whether anything changed (and listeners were told).
    pub fn set(&mut self, next: Status, kind: Option<ErrorKind>) -> bool {
        let next_kind = (next == Status::Error).then(|| kind.unwrap_or(ErrorKind::Other));
        if next == self.status && next_kind == self.error_kind {
            return false;
        }
        self.status = next;
        self.error_kind = next_kind;
        // A run that ended (either way) has no progress left to report.
        if !matches!(next, Status::Pulling | Status::Pushing) {
            self.progress = None;
        }
        self.notify();
        true
    }

    pub fn status(&self) -> Status {
        self.status
    }

    pub fn error(&self) -> Option<ErrorKind> {
        self.error_kind
    }

    pub fn error_label(&self) -> Option<&'static str> {
        error_label(self.error_kind)
    }

    /// Called by the pull as it applies a delta; `None` clears the counter.
    pub fn set_progress(&mut self, next: Option<Progress>) -> bool {
        if self.progress == next {
            return false;
        }
        self.progress = next;
        self.notify();
        true
    }

    pub fn progress(&self) -> Option<Progress> {
        self.progress
    }

    pub fn mark_synced(&mut self, at: u64) {
        self.last_synced_at = Some(at);
        self.notify();
    }

    pub fn last_synced_at(&self) -> Option<u64> {
        self.last_synced_at
    }

    /// Calls `listener` after every change. The returned id removes it again.
    pub fn subscribe(&mut self, listener: impl FnMut() + Send + 'static) -> u64 {
        self.next_listener += 1;
        self.listeners.push((self.next_listener, Box::new(listener)));
        self.next_listener
    }

    pub fn unsubscribe(&mut self, id: u64) {
        self.listeners.retain(|(other, _)| *other != id);
    }
}

impl Observer for StatusStore {
    fn set_status(&mut self, status: Status, kind: Option<ErrorKind>) {
        self.set(status, kind);
    }

    fn set_progress(&mut self, progress: Option<Progress>) {
        StatusStore::set_progress(self, progress);
    }

    fn mark_synced(&mut self, at: u64) {
        StatusStore::mark_synced(self, at);
    }
}

/// The four cases of `statusStore.test.ts`.
#[cfg(test)]
mod tests {
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;

    fn counted(store: &mut StatusStore) -> (Arc<AtomicUsize>, u64) {
        let seen = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&seen);
        let id = store.subscribe(move || {
            counter.fetch_add(1, Ordering::Relaxed);
        });
        (seen, id)
    }

    #[test]
    fn notifies_subscribers_when_progress_changes_not_only_the_coarse_status() {
        let mut store = StatusStore::new();
        let (seen, id) = counted(&mut store);
        store.set(Status::Pulling, None);
        store.set_progress(Some(Progress { done: 3, total: 10 }));
        assert_eq!(store.progress(), Some(Progress { done: 3, total: 10 }));
        assert_eq!(seen.load(Ordering::Relaxed), 2);

        // The same numbers again are not news.
        store.set_progress(Some(Progress { done: 3, total: 10 }));
        assert_eq!(seen.load(Ordering::Relaxed), 2);
        store.unsubscribe(id);
        store.set(Status::Idle, None);
        assert_eq!(seen.load(Ordering::Relaxed), 2, "an unsubscribed listener hears nothing");
    }

    #[test]
    fn drops_the_counter_when_the_run_ends_so_a_stale_count_never_lingers() {
        let mut store = StatusStore::new();
        store.set(Status::Pulling, None);
        store.set_progress(Some(Progress { done: 24, total: 126 }));
        store.set(Status::Idle, None);
        assert_eq!(store.progress(), None);
        assert_eq!(store.status(), Status::Idle);
    }

    #[test]
    fn remembers_when_the_last_good_sync_finished() {
        let mut store = StatusStore::new();
        let before = store.last_synced_at();
        store.mark_synced(1_700_000_000_000);
        assert_eq!(store.last_synced_at(), Some(1_700_000_000_000));
        assert_ne!(store.last_synced_at(), before);
    }

    #[test]
    fn keeps_why_a_run_failed_and_a_rejected_api_token_reads_as_such() {
        let mut store = StatusStore::new();
        let (seen, id) = counted(&mut store);
        store.set(Status::Error, None);
        assert_eq!(store.error(), Some(ErrorKind::Other));
        assert_eq!(store.error_label(), Some("sync failed"));
        // Same status, different reason: still news for the pill.
        store.set(Status::Error, Some(ErrorKind::Token));
        assert_eq!(store.error(), Some(ErrorKind::Token));
        assert_eq!(store.error_label(), Some("api token rejected"));
        assert_eq!(seen.load(Ordering::Relaxed), 2);
        store.set(Status::Idle, Some(ErrorKind::Token));
        assert_eq!(store.error(), None);
        assert_eq!(store.error_label(), None);
        store.unsubscribe(id);
    }

    #[test]
    fn the_status_at_launch_is_pending() {
        assert_eq!(StatusStore::new().status(), Status::Pending);
    }
}
