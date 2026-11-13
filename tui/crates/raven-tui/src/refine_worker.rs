//! The refine thread (R1, N4): the Anthropic calls behind ✦ refine, off the UI thread.
//!
//! It is `claudeRefineModel` of `desktop/src/lib/claudeRefine.ts` and the commands of
//! `desktop/src-tauri/src/refine.rs` in one place: the key is checked once per session with a
//! free request (`load`), then each chunk of the note is one streamed completion
//! (`complete`). The rewriting around the model — chunking, tidying, the "nothing invented"
//! check — is `raven_core::refine::refine_markdown`, which runs here too.
//!
//! The thread serves one run at a time, in the order asked; the manager on the UI thread never
//! has two refines running. A run is cancelled through a flag the thread polls while it waits
//! on the network. The key lives here as a [`Secret`] and goes nowhere but the request header.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use crossbeam_channel::{Receiver, Sender, unbounded};
use raven_core::refine::{ChatMessage, RefineModel, RefineWork, refine_markdown};
use raven_net::refine::{Anthropic, CHECKING_KEY, Usage, request_body};
use raven_net::{HttpClient, Policy};
use raven_store::Secret;

use crate::event::Event;

/// What the app asks for. The runtime carries each out: runs and cancellations go to the
/// thread, a key goes to the key file first.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RefineRequest {
    /// One run of the manager: check the key if this session has not, then (for a note)
    /// refine `work.source`.
    Run(RefineWork),
    /// Stop a run. It ends with an error the manager no longer listens for.
    Cancel(u64),
    /// Settings → refine, "save": keep this key in the key file and use it from now on.
    /// Answered by [`RefineEvent::KeySaved`].
    SaveKey(Secret),
    /// "remove key": forget the stored key. Answered by [`RefineEvent::KeyRemoved`].
    RemoveKey,
}

#[derive(Clone, Debug, PartialEq)]
pub enum RefineEvent {
    /// `load`'s progress: what the status reads while the key is checked.
    Progress {
        run: u64,
        progress: f64,
        text: String,
    },
    /// The key works (or the reason it does not).
    Loaded {
        run: u64,
        result: Result<(), String>,
    },
    /// The refined markdown, or why there is none; `usage` is what the run cost.
    Finished {
        run: u64,
        result: Result<String, String>,
        usage: Usage,
    },
    /// The key was stored; `Err` says why it could not be.
    KeySaved(Result<(), String>),
    KeyRemoved(Result<(), String>),
}

/// The refine client: everything a run needs. A test drives one inline; the app's lives on
/// the refine thread.
pub struct Service {
    http: HttpClient,
    anthropic: Anthropic,
    runtime: tokio::runtime::Runtime,
    key: Secret,
    /// The key was checked once this session; a new key resets it (`verified` in `claudeRefine.ts`).
    verified: bool,
}

impl Service {
    pub fn new(policy: Policy, api_base: &str, key: Secret) -> Result<Self, String> {
        let http = HttpClient::new(policy).map_err(|error| error.to_string())?;
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|error| error.to_string())?;
        Ok(Self { anthropic: Anthropic::new(http.clone(), api_base), http, runtime, key, verified: false })
    }

    /// `saveClaudeApiKey` / `remove`: the key to use from now on (an empty one: none).
    pub fn set_key(&mut self, key: Secret) {
        self.key = key;
        self.verified = false;
    }

    /// Requests the guard refused (a test fails on any).
    pub fn blocked(&self) -> Vec<String> {
        self.http.blocked()
    }

    /// How many requests were sent.
    pub fn sent(&self) -> usize {
        self.http.requests()
    }

    /// Carries out one run, reporting through `emit`.
    pub fn run(&mut self, work: &RefineWork, cancel: &AtomicBool, emit: &mut dyn FnMut(RefineEvent)) {
        let run = work.run;
        // `claudeRefineModel.load`: one free request proves the key, once per session.
        if !self.verified {
            emit(RefineEvent::Progress { run, progress: 0.0, text: CHECKING_KEY.to_owned() });
            if let Err(message) = self.runtime.block_on(self.anthropic.check_key(&self.key)) {
                emit(RefineEvent::Loaded { run, result: Err(message) });
                return;
            }
            self.verified = true;
        }
        emit(RefineEvent::Loaded { run, result: Ok(()) });
        // A run without a note is the key check alone (settings → refine, "save").
        if work.note_id.is_none() {
            return;
        }
        let mut model = Model { service: self, cancel, usage: Usage::default() };
        let result = refine_markdown(&mut model, &work.source, &work.title, work.selection, None);
        let usage = model.usage;
        emit(RefineEvent::Finished { run, result, usage });
    }
}

/// One completion per call, streamed (`refine_complete`).
struct Model<'a> {
    service: &'a Service,
    cancel: &'a AtomicBool,
    usage: Usage,
}

impl RefineModel for Model<'_> {
    fn complete(
        &mut self,
        messages: &[ChatMessage],
        on_delta: &mut dyn FnMut(&str),
    ) -> Result<String, String> {
        let service = self.service;
        let body = request_body(messages);
        let completion = service.runtime.block_on(service.anthropic.complete(
            &service.key,
            &body,
            on_delta,
            self.cancel,
        ))?;
        self.usage.add(completion.usage);
        Ok(completion.text)
    }
}

/// What the thread needs to build its client. It is built there, on the first run: reading
/// the system's trust store for TLS takes longer than a frame may wait, and most sessions
/// never refine.
pub struct Launch {
    pub policy: Policy,
    /// Where Anthropic is (`raven_net::refine::api_base`).
    pub api_base: String,
    pub key: Secret,
}

enum Job {
    Run(RefineWork, Arc<AtomicBool>),
    SetKey(Secret),
}

/// The UI thread's end of the refine thread.
pub struct Handle {
    jobs: Sender<Job>,
    /// The cancel flag of every run that may still be going.
    flags: Vec<(u64, Arc<AtomicBool>)>,
}

impl Handle {
    pub fn run(&mut self, work: RefineWork) {
        // A flag nobody else holds belongs to a run that has ended.
        self.flags.retain(|(_, flag)| Arc::strong_count(flag) > 1);
        let flag = Arc::new(AtomicBool::new(false));
        self.flags.push((work.run, Arc::clone(&flag)));
        let _ = self.jobs.send(Job::Run(work, flag));
    }

    pub fn cancel(&self, run: u64) {
        for (_, flag) in self.flags.iter().filter(|(id, _)| *id == run) {
            flag.store(true, Ordering::Relaxed);
        }
    }

    pub fn set_key(&self, key: Secret) {
        let _ = self.jobs.send(Job::SetKey(key));
    }

    /// Stops whatever is running: the app is leaving.
    pub fn cancel_all(&self) {
        for (_, flag) in &self.flags {
            flag.store(true, Ordering::Relaxed);
        }
    }
}

/// Starts the thread. It ends when the handle is dropped; it is not waited for at exit — a
/// refine in flight is abandoned, and nothing it holds needs saving.
pub fn spawn(launch: Launch, events: Sender<Event>) -> Handle {
    let (jobs, requests): (Sender<Job>, Receiver<Job>) = unbounded();
    let _ = std::thread::Builder::new().name("refine".to_owned()).spawn(move || {
        let Launch { policy, api_base, mut key } = launch;
        let mut service: Option<Service> = None;
        for job in requests {
            match job {
                Job::SetKey(next) => match &mut service {
                    Some(service) => service.set_key(next),
                    None => key = next,
                },
                Job::Run(work, cancel) => {
                    let mut emit = |event: RefineEvent| drop(events.send(Event::Refine(event)));
                    if service.is_none() {
                        match Service::new(policy, &api_base, key.clone()) {
                            Ok(built) => service = Some(built),
                            Err(error) => {
                                let message = format!("could not reach anthropic: {error}");
                                emit(RefineEvent::Loaded { run: work.run, result: Err(message) });
                                continue;
                            }
                        }
                    }
                    if let Some(service) = &mut service {
                        service.run(&work, &cancel, &mut emit);
                    }
                }
            }
        }
    });
    Handle { jobs, flags: Vec::new() }
}
