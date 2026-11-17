//! `RefineManager`: whether the model is set up, and a queue of refines keyed by note.
//!
//! The original is a class of promises: it awaits the model itself. Here the model call lives
//! on a worker thread, so the same class is written as a state machine — [`RefineManager::start_next`]
//! hands out the next piece of work, and what the worker reports comes back through
//! [`load_progress`](RefineManager::load_progress), [`loaded`](RefineManager::loaded) and
//! [`finished`](RefineManager::finished). The states, their order and their texts are the
//! original's; `golden/expected/refine.json` records the TypeScript's snapshots for the
//! scenarios of `refine.test.ts` and the tests replay them here.

use serde::Serialize;

use super::report::{RefineReport, refine_report};

/// The part of the note being refined: a highlighted range, or the whole note.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
pub struct RefineRange {
    pub from: usize,
    pub to: usize,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(tag = "phase", rename_all = "lowercase")]
pub enum RefineState {
    Queued,
    Loading {
        progress: f64,
        text: String,
    },
    Refining,
    /// Finished; written into the note the next time it is on screen.
    Review {
        output: String,
        report: RefineReport,
    },
    /// Written into the note; Revert puts `before` back over `range`.
    Applied {
        before: String,
        range: RefineRange,
        report: RefineReport,
    },
    Error {
        message: String,
    },
}

/// One note's refine. It lives in the manager, not in a screen, so it keeps going while you
/// work elsewhere; the result lands in the note as soon as the note is on screen (no Keep
/// step), with Revert available until dismissed.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RefineJob {
    pub note_id: String,
    pub title: String,
    pub source: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub range: Option<RefineRange>,
    pub state: RefineState,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(tag = "state", rename_all = "lowercase")]
pub enum ModelStatus {
    Checking,
    Missing,
    Installing { progress: f64, text: String },
    Ready,
    Error { message: String },
}

pub fn is_refine_busy(job: Option<&RefineJob>) -> bool {
    job.is_some_and(|job| {
        matches!(job.state, RefineState::Queued | RefineState::Loading { .. } | RefineState::Refining)
    })
}

/// What a worker is asked to do: make the model ready, then (for a note) refine `source`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RefineWork {
    /// Names this run in everything the worker reports back.
    pub run: u64,
    /// `None` for a set-up on its own (the key was just saved in settings).
    pub note_id: Option<String>,
    pub source: String,
    pub title: String,
    pub selection: bool,
}

#[derive(Debug)]
struct Run {
    id: u64,
    note_id: Option<String>,
    /// The run is setting the model up (it was not ready when the run began), so its progress
    /// is the model's too.
    installs: bool,
    /// Cancelled or dismissed: what it still reports changes no job.
    dead: bool,
    loaded: bool,
}

/// The app's one refine engine: whether the model is installed (settings, the first-run
/// prompt) and a queue of refines keyed by note. Jobs run one at a time (one model) in the
/// background; a finished job waits in `review` until it is written into its note.
#[derive(Debug)]
pub struct RefineManager {
    name: String,
    model: ModelStatus,
    /// In the order they were queued, like the keys of the original's object.
    jobs: Vec<RefineJob>,
    /// The job a worker is on. One at a time.
    running: Option<Run>,
    /// A set-up on its own, next to (never instead of) a job.
    installing: Option<Run>,
    runs: u64,
    revision: u64,
    #[cfg(test)]
    pub(crate) history: Vec<(ModelStatus, Vec<RefineJob>)>,
}

impl RefineManager {
    /// `name` is the model's, for the status strip and settings ("gpt-6-luna" in the terminal app).
    pub fn new(name: &str) -> Self {
        Self {
            name: name.to_owned(),
            model: ModelStatus::Checking,
            jobs: Vec::new(),
            running: None,
            installing: None,
            runs: 0,
            revision: 0,
            #[cfg(test)]
            history: Vec::new(),
        }
    }

    pub fn name(&self) -> &str {
        &self.name
    }

    /// Another model from now on (`[refine] model` changed in settings.toml).
    pub fn set_name(&mut self, name: &str) {
        if self.name != name {
            name.clone_into(&mut self.name);
            self.changed();
        }
    }

    pub fn model(&self) -> &ModelStatus {
        &self.model
    }

    pub fn jobs(&self) -> &[RefineJob] {
        &self.jobs
    }

    pub fn job(&self, note_id: &str) -> Option<&RefineJob> {
        self.jobs.iter().find(|job| job.note_id == note_id)
    }

    /// Goes up with every change, so a screen can tell whether to draw again.
    pub fn revision(&self) -> u64 {
        self.revision
    }

    /// Whether the model is set up on this device (a key is saved), or why that is not known.
    pub fn check_model(&mut self, installed: Result<bool, String>) {
        if matches!(self.model, ModelStatus::Installing { .. } | ModelStatus::Ready) {
            return;
        }
        self.set_model(match installed {
            Ok(true) => ModelStatus::Ready,
            Ok(false) => ModelStatus::Missing,
            Err(message) => ModelStatus::Error { message },
        });
    }

    /// Sets the model up on its own. Callers while one is under way share it (`None`).
    pub fn install(&mut self) -> Option<RefineWork> {
        if self.installing.is_some() || self.running.as_ref().is_some_and(|run| run.installs && !run.loaded) {
            return None;
        }
        let id = self.next_run();
        self.installing = Some(Run { id, note_id: None, installs: true, dead: false, loaded: false });
        self.set_model(ModelStatus::Installing { progress: 0.0, text: self.setting_up() });
        Some(RefineWork {
            run: id,
            note_id: None,
            source: String::new(),
            title: String::new(),
            selection: false,
        })
    }

    /// The model's setup is forgotten on this device (the caller deletes the key). Returns the
    /// runs to cancel.
    pub fn remove(&mut self) -> Vec<u64> {
        let busy: Vec<String> =
            self.jobs.iter().filter(|job| is_refine_busy(Some(job))).map(|job| job.note_id.clone()).collect();
        let cancelled = busy.iter().filter_map(|note_id| self.dismiss(note_id)).collect();
        self.set_model(ModelStatus::Missing);
        cancelled
    }

    /// Queues a refine of this note's text. A note already refining (or awaiting review) is
    /// left alone.
    pub fn refine(&mut self, note_id: &str, source: &str, title: &str, range: Option<RefineRange>) -> bool {
        if self.job(note_id).is_some() {
            return false;
        }
        self.set_job(RefineJob {
            note_id: note_id.to_owned(),
            title: title.to_owned(),
            source: source.to_owned(),
            range,
            state: RefineState::Queued,
        });
        true
    }

    /// The finished refine was written into the note; remember what it replaced for Revert.
    pub fn applied(&mut self, note_id: &str, before: &str, range: RefineRange) {
        let Some(job) = self.job(note_id) else { return };
        let RefineState::Review { report, .. } = &job.state else { return };
        let state = RefineState::Applied { before: before.to_owned(), range, report: report.clone() };
        self.set_state(note_id, state);
    }

    /// Cancels a note's refine, or closes its review/error. The note is untouched either way.
    /// Returns the run to cancel, when a worker is on it.
    pub fn dismiss(&mut self, note_id: &str) -> Option<u64> {
        let cancelled = match &mut self.running {
            Some(run) if !run.dead && run.note_id.as_deref() == Some(note_id) => {
                run.dead = true;
                Some(run.id)
            }
            _ => None,
        };
        self.jobs.retain(|job| job.note_id != note_id);
        self.changed();
        cancelled
    }

    /// The next queued job, if no worker is on one: the job moves to `loading` and the work
    /// goes to a worker. Call again whenever a run ends.
    pub fn start_next(&mut self) -> Option<RefineWork> {
        if self.running.is_some() {
            return None;
        }
        let job = self.jobs.iter().find(|job| job.state == RefineState::Queued)?.clone();
        let id = self.next_run();
        let installs = self.model != ModelStatus::Ready;
        self.running =
            Some(Run { id, note_id: Some(job.note_id.clone()), installs, dead: false, loaded: false });
        if installs {
            let text = self.setting_up();
            self.set_state(&job.note_id, RefineState::Loading { progress: 0.0, text: text.clone() });
            if self.installing.is_none() {
                self.set_model(ModelStatus::Installing { progress: 0.0, text: text.clone() });
            }
            self.set_state(&job.note_id, RefineState::Loading { progress: 0.0, text });
        } else {
            // Set up but maybe not ready yet (fresh launch): a key check.
            let text = format!("starting {}…", self.name);
            self.set_state(&job.note_id, RefineState::Loading { progress: 0.0, text });
        }
        Some(RefineWork {
            run: id,
            note_id: Some(job.note_id),
            source: job.source,
            title: job.title,
            selection: job.range.is_some(),
        })
    }

    /// The worker's progress while it makes the model ready.
    pub fn load_progress(&mut self, run: u64, progress: f64, text: &str) {
        let Some((installs, note_id)) = self.run(run).map(|run| (run.installs, run.live_note())) else {
            return;
        };
        if installs && matches!(self.model, ModelStatus::Installing { .. }) {
            self.set_model(ModelStatus::Installing { progress, text: text.to_owned() });
        }
        if let Some(note_id) = note_id {
            self.set_state(&note_id, RefineState::Loading { progress, text: text.to_owned() });
        }
    }

    /// The model is ready (the job moves on to `refining`), or could not be made ready: the
    /// run ends there, with the reason on the job and — when it was setting the model up — on
    /// the model.
    pub fn loaded(&mut self, run: u64, result: Result<(), String>) {
        let Some((installs, note_id)) = self.run(run).map(|run| (run.installs, run.live_note())) else {
            return;
        };
        let setting_up = installs && matches!(self.model, ModelStatus::Installing { .. });
        match result {
            Ok(()) => {
                if setting_up {
                    self.set_model(ModelStatus::Ready);
                }
                if let Some(run) = self.running.as_mut().filter(|running| running.id == run) {
                    run.loaded = true;
                }
                if let Some(note_id) = note_id {
                    self.set_state(&note_id, RefineState::Refining);
                }
                if self.installing.as_ref().is_some_and(|install| install.id == run) {
                    self.installing = None;
                }
            }
            Err(message) => {
                if setting_up {
                    self.set_model(ModelStatus::Error { message: message.clone() });
                }
                if let Some(note_id) = note_id {
                    self.set_state(&note_id, RefineState::Error { message });
                }
                self.end(run);
            }
        }
    }

    /// The refine came back: the job waits in `review` with its report, or shows the error.
    pub fn finished(&mut self, run: u64, result: Result<String, String>) {
        let Some(note_id) = self.run(run).map(Run::live_note) else { return };
        if let Some(note_id) = note_id
            && let Some(job) = self.job(&note_id)
        {
            let state = match result {
                Ok(output) => {
                    let report = refine_report(&job.source, &output);
                    RefineState::Review { output, report }
                }
                Err(message) => RefineState::Error { message },
            };
            self.set_state(&note_id, state);
        }
        self.end(run);
    }

    fn setting_up(&self) -> String {
        format!("setting up {}…", self.name)
    }

    fn next_run(&mut self) -> u64 {
        self.runs += 1;
        self.runs
    }

    fn run(&self, id: u64) -> Option<&Run> {
        [&self.running, &self.installing].into_iter().flatten().find(|run| run.id == id)
    }

    fn end(&mut self, id: u64) {
        if self.running.as_ref().is_some_and(|run| run.id == id) {
            self.running = None;
        }
        if self.installing.as_ref().is_some_and(|run| run.id == id) {
            self.installing = None;
        }
    }

    fn set_model(&mut self, model: ModelStatus) {
        self.model = model;
        self.changed();
    }

    fn set_job(&mut self, job: RefineJob) {
        match self.jobs.iter_mut().find(|existing| existing.note_id == job.note_id) {
            Some(existing) => *existing = job,
            None => self.jobs.push(job),
        }
        self.changed();
    }

    fn set_state(&mut self, note_id: &str, state: RefineState) {
        if let Some(job) = self.jobs.iter_mut().find(|job| job.note_id == note_id) {
            job.state = state;
            self.changed();
        }
    }

    fn changed(&mut self) {
        self.revision += 1;
        #[cfg(test)]
        self.history.push((self.model.clone(), self.jobs.clone()));
    }
}

impl Run {
    /// The note whose job this run may still update.
    fn live_note(&self) -> Option<String> {
        if self.dead { None } else { self.note_id.clone() }
    }
}
