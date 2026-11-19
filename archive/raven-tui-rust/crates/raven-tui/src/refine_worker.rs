//! The refine thread (R1, N4; v2 V2): the OpenAI calls behind ✦ refine, off the UI thread.
//!
//! The key is checked once per session with a free request (`GET /v1/models/{model}`), then
//! each chunk of the note is one streamed completion (`POST /v1/responses`). The rewriting
//! around the model — chunking, tidying, the "nothing invented" check — is
//! `raven_core::refine::refine_markdown`, which runs here too.
//!
//! The thread serves one run at a time, in the order asked; the manager on the UI thread never
//! has two refines running. A run is cancelled through a flag the thread polls while it waits
//! on the network. The key lives here as a [`Secret`] and goes nowhere but the request header.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use crossbeam_channel::{Receiver, Sender, unbounded};
use raven_core::refine::{ChatMessage, RefineModel, RefineWork, refine_markdown};
use raven_net::refine::{CHECKING_KEY, DEFAULT_EFFORT, MODEL_ID, OpenAi, Usage, request_body};
use raven_net::{HttpClient, Policy};
use raven_store::Secret;

use crate::event::Event;

/// What a refine is sent with: the key (settings.toml's `openai_api_key` or `OPENAI_API_KEY`)
/// and `[refine] model` / `effort`. Its `Debug` shows no key.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Config {
    pub key: Secret,
    pub model: String,
    pub effort: String,
}

impl Default for Config {
    fn default() -> Self {
        Self { key: Secret::default(), model: MODEL_ID.to_owned(), effort: DEFAULT_EFFORT.to_owned() }
    }
}

/// What the app asks for. The runtime hands each to the thread.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RefineRequest {
    /// One run of the manager: check the key if this session has not, then (for a note)
    /// refine `work.source`.
    Run(RefineWork),
    /// Stop a run. It ends with an error the manager no longer listens for.
    Cancel(u64),
    /// settings.toml changed the key, the model or the effort: used from the next run.
    Configure(Config),
}

#[derive(Clone, Debug, PartialEq)]
pub enum RefineEvent {
    /// The progress of the key check: what the status reads meanwhile.
    Progress { run: u64, progress: f64, text: String },
    /// The key works (or the reason it does not).
    Loaded { run: u64, result: Result<(), String> },
    /// The refined markdown, or why there is none; `usage` is what the run cost.
    Finished { run: u64, result: Result<String, String>, usage: Usage },
}

/// The refine client: everything a run needs. A test drives one inline; the app's lives on
/// the refine thread.
pub struct Service {
    http: HttpClient,
    openai: OpenAi,
    runtime: tokio::runtime::Runtime,
    config: Config,
    /// The key was checked once this session for this model; a new key or model resets it.
    verified: bool,
}

impl Service {
    pub fn new(policy: Policy, api_base: &str, config: Config) -> Result<Self, String> {
        let http = HttpClient::new(policy).map_err(|error| error.to_string())?;
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|error| error.to_string())?;
        Ok(Self { openai: OpenAi::new(http.clone(), api_base), http, runtime, config, verified: false })
    }

    /// The key, model and effort to use from now on (an empty key: none).
    pub fn configure(&mut self, config: Config) {
        if config.key != self.config.key || config.model != self.config.model {
            self.verified = false;
        }
        self.config = config;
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
        // One free request proves the key, once per session.
        if !self.verified {
            emit(RefineEvent::Progress { run, progress: 0.0, text: CHECKING_KEY.to_owned() });
            let check = self.openai.check_key(&self.config.key, &self.config.model);
            if let Err(message) = self.runtime.block_on(check) {
                emit(RefineEvent::Loaded { run, result: Err(message) });
                return;
            }
            self.verified = true;
        }
        emit(RefineEvent::Loaded { run, result: Ok(()) });
        // A run without a note is the key check alone.
        if work.note_id.is_none() {
            return;
        }
        let mut model = Model { service: self, cancel, usage: Usage::default() };
        let result = refine_markdown(&mut model, &work.source, &work.title, work.selection, None);
        let usage = model.usage;
        emit(RefineEvent::Finished { run, result, usage });
    }
}

/// One completion per call, streamed.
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
        let config = &service.config;
        let body = request_body(messages, &config.model, &config.effort);
        let completion =
            service.runtime.block_on(service.openai.complete(&config.key, &body, on_delta, self.cancel))?;
        self.usage.add(&config.model, completion.tokens);
        Ok(completion.text)
    }
}

/// What the thread needs to build its client. It is built there, on the first run: reading
/// the system's trust store for TLS takes longer than a frame may wait, and most sessions
/// never refine.
pub struct Launch {
    pub policy: Policy,
    /// Where OpenAI is (`raven_net::refine::api_base`).
    pub api_base: String,
    pub config: Config,
}

enum Job {
    Run(RefineWork, Arc<AtomicBool>),
    Configure(Config),
}

/// The UI thread's end of the refine thread.
pub struct Handle {
    jobs: Sender<Job>,
    /// The cancel flag of every run that may still be going.
    flags: Vec<(u64, Arc<AtomicBool>)>,
}

impl Handle {
    /// Carries out one request of the app.
    pub fn handle(&mut self, request: RefineRequest) {
        match request {
            RefineRequest::Run(work) => self.run(work),
            RefineRequest::Cancel(run) => self.cancel(run),
            RefineRequest::Configure(config) => self.configure(config),
        }
    }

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

    pub fn configure(&self, config: Config) {
        let _ = self.jobs.send(Job::Configure(config));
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
        let Launch { policy, api_base, mut config } = launch;
        let mut service: Option<Service> = None;
        for job in requests {
            match job {
                Job::Configure(next) => match &mut service {
                    Some(service) => service.configure(next),
                    None => config = next,
                },
                Job::Run(work, cancel) => {
                    let mut emit = |event: RefineEvent| drop(events.send(Event::Refine(event)));
                    if service.is_none() {
                        match Service::new(policy, &api_base, config.clone()) {
                            Ok(built) => service = Some(built),
                            Err(error) => {
                                let message = format!("could not reach openai: {error}");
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

#[cfg(test)]
mod tests {
    use raven_net::refine::{API_BASE, KEY_ENV, TEST_URL_ENV, api_base};

    use super::*;
    use crate::runtime::NetConfig;

    fn work(note: Option<&str>) -> RefineWork {
        RefineWork {
            run: 7,
            note_id: note.map(str::to_owned),
            source: "met w/ sam abt the roadmap - need too ship sync first".to_owned(),
            title: "Roadmap".to_owned(),
            selection: false,
        }
    }

    fn keyed(key: &str) -> Config {
        Config { key: Secret::new(key), ..Config::default() }
    }

    /// The loopback guard: a client that may only reach loopback refuses OpenAI's address
    /// before a socket is opened, and records that it did.
    #[test]
    fn under_the_loopback_guard_nothing_is_sent_to_openai() {
        let mut service =
            Service::new(Policy::LoopbackOnly, API_BASE, keyed("sk-proj-test")).expect("a client");
        let mut events = Vec::new();
        service.run(&work(Some("n1")), &AtomicBool::new(false), &mut |event| events.push(event));
        let refused = "could not reach openai: blocked a request to \
                       https://api.openai.com/v1/models/gpt-6-luna: this run may only reach loopback";
        assert_eq!(
            events,
            [
                RefineEvent::Progress { run: 7, progress: 0.0, text: CHECKING_KEY.to_owned() },
                RefineEvent::Loaded { run: 7, result: Err(refused.to_owned()) },
            ]
        );
        assert_eq!(service.blocked(), ["https://api.openai.com/v1/models/gpt-6-luna"]);
        assert_eq!(service.sent(), 0);
    }

    /// What turns the guard on for a run: naming a test server of either kind. A test URL
    /// that is not loopback does not move OpenAI anywhere — the real address stays, and the
    /// guard refuses it.
    #[test]
    fn naming_a_fake_openai_turns_the_guard_on() {
        let env = |pairs: &'static [(&'static str, &'static str)]| {
            move |name: &str| pairs.iter().find(|(key, _)| *key == name).map(|(_, value)| (*value).to_owned())
        };
        let fake = NetConfig::from_env(env(&[(TEST_URL_ENV, "http://127.0.0.1:4010")]));
        assert_eq!(fake.policy, Policy::LoopbackOnly);
        assert_eq!(api_base(fake.test_openai_url.as_deref()), "http://127.0.0.1:4010");

        let mistyped = NetConfig::from_env(env(&[(TEST_URL_ENV, "https://api.openai.com")]));
        assert_eq!(mistyped.policy, Policy::LoopbackOnly);
        assert_eq!(api_base(mistyped.test_openai_url.as_deref()), API_BASE);

        let pinned = NetConfig::from_env(env(&[("RAVEN_TEST_API_URL", "http://127.0.0.1:4011")]));
        assert_eq!(pinned.policy, Policy::LoopbackOnly);
        assert_eq!(api_base(pinned.test_openai_url.as_deref()), API_BASE);

        // A key in the environment is carried as a secret and blank ones are none.
        let keyed = NetConfig::from_env(env(&[(KEY_ENV, " sk-proj-env ")]));
        assert_eq!(keyed.env_openai_key.as_ref().map(Secret::expose), Some("sk-proj-env"));
        assert!(!format!("{keyed:?}").contains("sk-proj-env"));
        assert!(NetConfig::from_env(env(&[(KEY_ENV, "  ")])).env_openai_key.is_none());
        // The old variable means nothing any more.
        assert!(NetConfig::from_env(env(&[("ANTHROPIC_API_KEY", "sk-ant")])).env_openai_key.is_none());
    }

    #[test]
    fn a_new_key_or_model_is_checked_again_an_effort_is_not() {
        let mut service = Service::new(Policy::LoopbackOnly, API_BASE, keyed("a")).expect("a client");
        service.verified = true;
        service.configure(Config { effort: "high".to_owned(), ..keyed("a") });
        assert!(service.verified);
        service.configure(Config { model: "gpt-6-sol".to_owned(), ..keyed("a") });
        assert!(!service.verified);
        service.verified = true;
        service.configure(Config { model: "gpt-6-sol".to_owned(), ..keyed("b") });
        assert!(!service.verified);
        assert!(!format!("{:?}", keyed("sk-proj-secret")).contains("sk-proj-secret"));
    }

    #[test]
    fn a_cancelled_flag_is_set_for_its_run_only() {
        let (events, _kept) = unbounded();
        let mut handle = spawn(
            Launch { policy: Policy::LoopbackOnly, api_base: API_BASE.to_owned(), config: Config::default() },
            events,
        );
        let flag = |handle: &Handle, run: u64| {
            handle.flags.iter().find(|(id, _)| *id == run).map(|(_, flag)| flag.load(Ordering::Relaxed))
        };
        handle.flags.push((1, Arc::new(AtomicBool::new(false))));
        handle.flags.push((2, Arc::new(AtomicBool::new(false))));
        // Held elsewhere, as the thread holds the flag of a run it is working on.
        let _held: Vec<_> = handle.flags.iter().map(|(_, flag)| Arc::clone(flag)).collect();
        handle.cancel(2);
        assert_eq!((flag(&handle, 1), flag(&handle, 2)), (Some(false), Some(true)));
        handle.cancel_all();
        assert_eq!(flag(&handle, 1), Some(true));
    }
}
