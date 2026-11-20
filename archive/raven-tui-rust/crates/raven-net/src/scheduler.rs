//! When to sync — a port of the timers in `shared/notesEngine/src/sync/scheduler.ts`, as a
//! state machine with no clock of its own: the app tells it the time, asks it for its next
//! deadline, and starts a run when it says so. That is what lets a test move the clock.
//!
//! - [`Scheduler::start`]: `startAutoSync` — one run now, then one every interval.
//! - [`Scheduler::sync_now`]: `syncNow` — a run, unless one is already going (callers share it).
//! - [`Scheduler::kick_push`]: `kickPush` — a run 1.5 s after the last local write.

/// A push follows a local write by this long; a burst of writes is one push.
pub const PUSH_DEBOUNCE_MS: u64 = 1500;
/// A full sync runs this often.
pub const DEFAULT_INTERVAL_MS: u64 = 30 * 1000;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Scheduler {
    interval_ms: u64,
    syncing: bool,
    push_at: Option<u64>,
    interval_at: Option<u64>,
}

impl Default for Scheduler {
    fn default() -> Self {
        Self::new(DEFAULT_INTERVAL_MS)
    }
}

impl Scheduler {
    pub fn new(interval_ms: u64) -> Self {
        Self { interval_ms, syncing: false, push_at: None, interval_at: None }
    }

    /// Starts the periodic runs. Returns whether a run starts now.
    pub fn start(&mut self, now: u64) -> bool {
        self.interval_at = Some(now + self.interval_ms);
        self.sync_now()
    }

    pub fn is_started(&self) -> bool {
        self.interval_at.is_some()
    }

    /// Stops the timers (the uninstaller `startAutoSync` returns).
    pub fn stop(&mut self) {
        self.interval_at = None;
        self.push_at = None;
    }

    /// Asks for a run. `false` when one is already going: the caller's request is served by it.
    pub fn sync_now(&mut self) -> bool {
        !std::mem::replace(&mut self.syncing, true)
    }

    /// The run that was started has ended, either way.
    pub fn finished(&mut self) {
        self.syncing = false;
    }

    pub fn is_syncing(&self) -> bool {
        self.syncing
    }

    /// A local write happened: (re)starts the debounce. Returns whether the status should read
    /// "pending" — it should unless a run is in flight, whose own status stays.
    pub fn kick_push(&mut self, now: u64) -> bool {
        self.push_at = Some(now + PUSH_DEBOUNCE_MS);
        !self.syncing
    }

    /// When [`tick`](Self::tick) next has something to do.
    pub fn next_deadline(&self) -> Option<u64> {
        match (self.push_at, self.interval_at) {
            (Some(a), Some(b)) => Some(a.min(b)),
            (a, b) => a.or(b),
        }
    }

    /// Fires the timers that are due at `now`. Returns whether a run starts.
    pub fn tick(&mut self, now: u64) -> bool {
        let mut due = false;
        if self.push_at.is_some_and(|at| at <= now) {
            self.push_at = None;
            due = true;
        }
        if self.interval_at.is_some_and(|at| at <= now) {
            self.interval_at = Some(now + self.interval_ms);
            due = true;
        }
        due && self.sync_now()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_constants_are_the_typescript_ones() {
        let source = include_str!("../../../../../shared/notesEngine/src/sync/scheduler.ts");
        assert!(source.contains(&format!("const PUSH_DEBOUNCE_MS = {PUSH_DEBOUNCE_MS}")), "debounce drifted");
        assert!(source.contains("const DEFAULT_INTERVAL_MS = 30 * 1000"), "interval drifted");
        assert_eq!(DEFAULT_INTERVAL_MS, 30_000);
    }

    #[test]
    fn starting_runs_once_now_and_then_every_interval() {
        let mut scheduler = Scheduler::default();
        assert_eq!(scheduler.next_deadline(), None);
        assert!(scheduler.start(100), "the launch run");
        assert_eq!(scheduler.next_deadline(), Some(30_100));
        scheduler.finished();
        assert!(!scheduler.tick(30_099));
        assert!(scheduler.tick(30_100));
        assert_eq!(scheduler.next_deadline(), Some(60_100));
        scheduler.stop();
        assert_eq!(scheduler.next_deadline(), None);
    }

    #[test]
    fn a_burst_of_writes_is_one_push_after_the_last_of_them() {
        let mut scheduler = Scheduler::default();
        assert!(scheduler.kick_push(0), "nothing in flight: the status reads pending");
        assert!(scheduler.kick_push(1000));
        assert_eq!(scheduler.next_deadline(), Some(2500));
        assert!(!scheduler.tick(1500), "the first write's deadline was replaced");
        assert!(scheduler.tick(2500));
        assert_eq!(scheduler.next_deadline(), None);
    }

    #[test]
    fn a_request_during_a_run_is_served_by_that_run() {
        let mut scheduler = Scheduler::default();
        assert!(scheduler.sync_now());
        assert!(!scheduler.sync_now(), "single flight");
        assert!(!scheduler.kick_push(0), "the running sync keeps its status");
        // The debounce comes due while the run is still going: it is spent, not queued.
        assert!(!scheduler.tick(1500));
        assert_eq!(scheduler.next_deadline(), None);
        scheduler.finished();
        assert!(scheduler.sync_now());
    }
}
