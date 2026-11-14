//! The event loop and the threads around it.
//!
//! One UI thread owns the terminal and the [`App`]. It blocks on a single channel fed by the
//! input thread, the store thread, the index thread, the clipboard thread and the signal
//! thread, and draws a frame only after an event changed something: idle means no frames and
//! no wake-ups.

use std::io::{self, Write};
use std::path::PathBuf;
use std::time::{Duration, Instant};

use anyhow::{Context as _, bail};
use crossbeam_channel::{Receiver, RecvTimeoutError, Sender, unbounded};
use crossterm::event::{KeyCode, KeyEventKind};
use ratatui::Terminal;
use ratatui::backend::CrosstermBackend;
use raven_net::{Policy, resolve_api_url};
use raven_store::settings::keys;
use raven_store::token::{self, FileTokenStore, TokenStore as _};
use raven_store::{DataDir, Secret, Settings};

use crate::app::App;
use crate::attach::probe::{self, ImagesMode};
use crate::attach::worker::{self as files_worker, FilesEvent, FilesRequest};
use crate::clipboard;
use crate::event::{Command, Event, StoreRequest, SyncEvent, SyncRequest};
use crate::export_worker::{self, Printer};
use crate::graph::worker::{self as graph_worker, GraphRequest};
use crate::index_worker::{self, IndexRequest};
use crate::refine_worker::{self, RefineEvent, RefineRequest};
use crate::screens::explorer::Sort;
use crate::store_worker;
use crate::sync::Setup;
use crate::sync_worker;
use crate::terminal;
use crate::theme::Theme;

pub struct Config {
    pub data: DataDir,
    pub theme: Theme,
    pub clipboard: clipboard::Mode,
    pub enhanced_keys: bool,
    /// `RAVEN_TUI_FORCE_PANIC=1`: F12 panics on the UI thread, so the restore path can be tested.
    pub force_panic: bool,
    /// `RAVEN_TUI_STATS_FILE`: where to write the frame timings on exit (the budget checks read it).
    pub stats_file: Option<PathBuf>,
    /// When the process started, for the launch-to-first-frame figure.
    pub started: Instant,
    pub net: NetConfig,
    /// What "export pdf…" prints and opens with (`RAVEN_DESKTOP_BIN`, `RAVEN_TUI_OPENER`).
    pub printer: Printer,
    /// What the environment says about the terminal's graphics (phase 8).
    pub graphics: probe::Env,
    /// `RAVEN_TUI_IMAGES`: `auto`, or one way of showing pictures whatever the terminal says.
    pub images: Option<String>,
    /// mockup-pick (throwaway): the gallery that wraps the app. `None` in every real run.
    pub lens: Option<Box<dyn Lens>>,
}

/// mockup-pick (throwaway, `src/mockup`): something that stands between the loop and the app —
/// it sees every event first, draws the frame and may keep a command from running. Delete with
/// the gallery.
pub trait Lens {
    /// Handles one event; hands it to `app.update` itself when the app should see it.
    fn event(&mut self, app: &mut App, event: Event, now: u64) -> Vec<Command>;
    /// Draws the whole frame (the app inside it).
    fn view(&mut self, app: &mut App, frame: &mut ratatui::Frame);
    /// A command about to run: `None` keeps it from running. `events` answers it instead.
    fn command(&mut self, command: Command, events: &Sender<Event>) -> Option<Command>;
    /// Something of the gallery's own changed on screen.
    fn needs_draw(&self) -> bool;
    /// When the gallery next wants a tick.
    fn deadline(&self) -> Option<u64>;
    /// The terminal is about to be given back.
    fn finish(&mut self);
}

/// Where the server and the token come from, before the saved settings are read.
#[derive(Clone, Debug)]
pub struct NetConfig {
    /// `RAVEN_TEST_API_URL`: pins the run to a loopback server, whatever is saved.
    pub test_api_url: Option<String>,
    /// `RAVEN_API_URL`.
    pub env_api_url: Option<String>,
    /// `RAVEN_API_TOKEN`: wins for this run and is never written.
    pub env_token: Option<Secret>,
    /// What the HTTP client may reach.
    pub policy: Policy,
    /// `RAVEN_TEST_ANTHROPIC_URL`: a loopback server that stands in for Anthropic.
    pub test_anthropic_url: Option<String>,
    /// `ANTHROPIC_API_KEY`: wins for this run and is never written.
    pub env_anthropic_key: Option<Secret>,
}

impl NetConfig {
    /// Reads the environment. A pinned test server — ours or the one standing in for
    /// Anthropic — turns the loopback guard on by itself: a run that names either can reach
    /// nothing else, so neither the production server nor `api.anthropic.com`.
    pub fn from_env(var: impl Fn(&str) -> Option<String>) -> Self {
        let test_api_url = var("RAVEN_TEST_API_URL");
        let test_anthropic_url = var(raven_net::refine::TEST_URL_ENV);
        let pinned = test_api_url.is_some() || test_anthropic_url.is_some();
        let policy = if pinned { Policy::LoopbackOnly } else { Policy::from_env() };
        Self {
            test_api_url,
            env_api_url: var("RAVEN_API_URL"),
            env_token: var("RAVEN_API_TOKEN").map(Secret::new).filter(|token| !token.is_empty()),
            policy,
            test_anthropic_url,
            env_anthropic_key: var(raven_net::refine::KEY_ENV).map(Secret::new).filter(|key| !key.is_empty()),
        }
    }
}

fn wall_millis() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as u64)
}

/// Frame timings of one run.
#[derive(Clone, Debug, Default)]
pub struct Stats {
    pub frames: u64,
    /// Launch to the first frame on screen.
    pub first_frame_ms: Option<f64>,
    /// Launch to the first frame that shows the note list.
    pub first_listed_frame_ms: Option<f64>,
    pub draw_total_ms: f64,
    pub draw_max_ms: f64,
}

impl Stats {
    fn to_json(&self) -> String {
        serde_json::json!({
            "frames": self.frames,
            "firstFrameMs": self.first_frame_ms,
            "firstListedFrameMs": self.first_listed_frame_ms,
            "drawTotalMs": self.draw_total_ms,
            "drawMaxMs": self.draw_max_ms,
        })
        .to_string()
    }
}

/// Starts the input thread. With `ask` it first reads what the terminal answers about its
/// graphics (`attach::probe`, at most 150 ms, after the first frame) and reports that; keys
/// typed meanwhile are handed on as keys.
fn input_thread(events: Sender<Event>, ask: Option<probe::Env>) {
    use crossterm::event::Event as Input;
    std::thread::Builder::new()
        .name("input".to_owned())
        .spawn(move || {
            if let Some(env) = ask {
                let answers = probe::read_answers(probe::TIMEOUT);
                let mut probe = answers.decide(&env);
                // A terminal that does not say how big a cell is may still have told its driver.
                if answers.cell.is_none()
                    && let Some(cell) = probe::cell_from_window()
                {
                    probe.cell = cell;
                }
                let probed = FilesEvent::Probed(probe);
                if events.send(Event::Files(probed)).is_err() {
                    return;
                }
                for key in probe::typed_keys(&answers.typed) {
                    if events.send(Event::Key(key)).is_err() {
                        return;
                    }
                }
            }
            loop {
                let event = match crossterm::event::read() {
                    Ok(Input::Key(key)) => Event::Key(key),
                    Ok(Input::Mouse(mouse)) => Event::Mouse(mouse),
                    Ok(Input::Paste(text)) => Event::Paste(text),
                    Ok(Input::Resize(width, height)) => Event::Resize(width, height),
                    // Phase 9: coming back to the window refreshes what the server holds.
                    Ok(Input::FocusGained) => Event::FocusGained,
                    Ok(Input::FocusLost) => continue,
                    // The terminal is gone.
                    Err(_) => {
                        let _ = events.send(Event::Terminate);
                        break;
                    }
                };
                if events.send(event).is_err() {
                    break;
                }
            }
        })
        .expect("the input thread starts");
}

fn signal_thread(events: Sender<Event>) -> io::Result<()> {
    use signal_hook::consts::{SIGHUP, SIGINT, SIGTERM};
    let mut signals = signal_hook::iterator::Signals::new([SIGTERM, SIGHUP, SIGINT])?;
    std::thread::Builder::new().name("signals".to_owned()).spawn(move || {
        let mut asked = false;
        for _ in signals.forever() {
            // The first signal saves and leaves through the loop; a second one does not wait for it.
            if asked || events.send(Event::Terminate).is_err() {
                terminal::restore();
                std::process::exit(1);
            }
            asked = true;
        }
    })?;
    Ok(())
}

/// Runs the app until it quits. The terminal is restored before this returns, whatever happens.
pub fn run(mut config: Config) -> anyhow::Result<()> {
    let mut lens = config.lens.take();
    config.data.create()?;
    // S14: one app a data dir, refused before the terminal is taken. Held until `run` returns.
    let _instance = config.data.lock()?;
    // A settings file that cannot be read must not keep the notes out of reach.
    let settings_path = config.data.settings_path();
    let (mut settings, settings_error) = match Settings::load(&settings_path) {
        Ok(settings) => (settings, None),
        Err(error) => (Settings::in_memory(), Some(format!("settings.json was not read: {error}"))),
    };
    let sort = Sort::from_setting(settings.get_str(keys::NOTES_SORT));

    // The server and the token of this device (plan §3).
    let net = &config.net;
    let resolve = |saved: Option<&str>| {
        resolve_api_url(net.test_api_url.as_deref(), saved, net.env_api_url.as_deref(), config.data.is_dev())
    };
    let tokens = FileTokenStore::new(config.data.api_token_path());
    let env_token = net.env_token.as_ref().map(Secret::expose);
    let (api_token, token_error) = match token::resolve(env_token, &tokens) {
        Ok(found) => (found, None),
        Err(error) => (token::ApiToken::default(), Some(format!("the api token was not read: {error}"))),
    };
    let setup = Setup {
        server: resolve(settings.get_str(keys::SERVER)),
        default_server: resolve(None),
        pinned: net.test_api_url.is_some(),
        dev: config.data.is_dev(),
        token: api_token.value.clone(),
        token_from_env: api_token.from_env,
        wall_base: wall_millis().saturating_sub(config.started.elapsed().as_millis() as u64),
    };

    // The Anthropic key of ✦ refine: its own owner-only file in this app's data dir, behind the
    // same store as the API token. `ANTHROPIC_API_KEY` wins for the run and is never written.
    let refine_keys = FileTokenStore::new(config.data.anthropic_key_path());
    let env_key = net.env_anthropic_key.as_ref().map(Secret::expose);
    let (refine_key, key_error) = match token::resolve(env_key, &refine_keys) {
        Ok(found) => (found, None),
        Err(error) => {
            (token::ApiToken::default(), Some(format!("the anthropic api key was not read: {error}")))
        }
    };
    let refine_setup =
        crate::refine::Setup { has_key: !refine_key.value.is_empty(), from_env: refine_key.from_env };

    let (events_tx, events) = unbounded::<Event>();
    let (store_tx, store_rx) = unbounded::<StoreRequest>();
    let (clipboard_tx, clipboard_rx) = unbounded::<clipboard::Request>();
    let mut osc52 = clipboard::Osc52::default();
    let (sync_tx, sync_rx) = unbounded::<SyncRequest>();
    let store = store_worker::spawn(config.data.db_path(), store_rx, events_tx.clone());
    let sync = sync_worker::spawn(
        sync_worker::Launch {
            db_path: config.data.db_path(),
            blobs_dir: config.data.blobs_dir(),
            policy: net.policy.for_dev(config.data.is_dev()),
            server: setup.server.clone(),
            token: api_token.value,
        },
        sync_rx,
        events_tx.clone(),
    );
    // Phase 9: the remote thread — handwritten notes, links, connections — on the same guarded
    // client, server and token as sync. Not joined at exit: it holds nothing to save.
    let remote = crate::remote_worker::spawn(
        crate::remote_worker::Launch {
            blobs_dir: config.data.blobs_dir(),
            policy: net.policy.for_dev(config.data.is_dev()),
            server: setup.server.clone(),
            token: setup.token.clone(),
        },
        events_tx.clone(),
    );
    // Not joined at exit: nothing it holds needs saving, and leaving does not wait for a parse.
    let (index_tx, index_rx) = unbounded::<IndexRequest>();
    index_worker::spawn(index_rx, events_tx.clone());
    // Phase 10: the refine thread (its client is built on the first refine) and the export thread.
    let mut refiner = refine_worker::spawn(
        refine_worker::Launch {
            policy: net.policy.for_dev(config.data.is_dev()),
            api_base: raven_net::refine::api_base(net.test_anthropic_url.as_deref()),
            key: refine_key.value,
        },
        events_tx.clone(),
    );
    let export_dir = config.printer.default_dir();
    // Phase 8: the files thread (imports, decoding, PDF text), and what is known of the
    // terminal's graphics. A terminal that has not been asked yet is asked after the first frame.
    let (files_tx, files_rx) = unbounded::<FilesRequest>();
    files_worker::spawn(
        files_worker::Launch {
            db_path: config.data.db_path(),
            blobs_dir: config.data.blobs_dir(),
            printer: config.printer.clone(),
            pictures: match config.clipboard {
                clipboard::Mode::System => Box::new(files_worker::SystemPictures::default()),
                clipboard::Mode::Osc52 => Box::new(files_worker::NoPictures),
            },
        },
        files_rx,
        events_tx.clone(),
    );
    let images_mode = config
        .images
        .as_deref()
        .and_then(ImagesMode::named)
        .or_else(|| settings.get_str(probe::MODE_KEY).and_then(ImagesMode::named))
        .unwrap_or_default();
    let graphics_cache = settings.get(probe::CACHE_KEY).cloned();
    let known_graphics = probe::cached(graphics_cache.as_ref(), &config.graphics.id);
    let mut ask_terminal =
        (images_mode == ImagesMode::Auto && known_graphics.is_none() && !config.graphics.tmux)
            .then(|| config.graphics.clone());
    let attach_setup = crate::attach::Setup {
        mode: images_mode,
        probe: known_graphics
            .or_else(|| probe::cell_from_window().map(|cell| probe::Probe { cell, ..Default::default() })),
        terminal: config.graphics.id.clone(),
        cache: graphics_cache,
        collapsed: settings.get_str(crate::attach::COLLAPSED_KEY).map(str::to_owned),
        save_dir: export_dir.clone(),
    };
    let export_tx = export_worker::spawn(config.printer.clone(), events_tx.clone());
    // The graph thread (phase 7): builds and lays out the graph; asleep unless the tab moves.
    let (graph_tx, graph_rx) = unbounded::<GraphRequest>();
    graph_worker::spawn(graph_rx, events_tx.clone());
    // A run that may only reach this machine (every test) never starts a browser.
    let confined = net.test_api_url.is_some() || net.policy == Policy::LoopbackOnly;
    let opener = crate::browser::Opener::choose(
        std::env::var_os(crate::browser::LOG_ENV),
        confined,
        &config.printer.opener,
    );

    terminal::install_panic_hook();
    let guard = terminal::enter(config.enhanced_keys).context("could not take over the terminal")?;
    let size = crossterm::terminal::size().unwrap_or((80, 24));
    let mut app = App::new(config.theme.clone(), sort, size);
    app.notice = settings_error.or(token_error).or(key_error);
    crate::refine::start(&mut app, refine_setup);
    app.export.dir = export_dir;
    crate::attach::start(&mut app, attach_setup);
    app.modes = crate::screens::note::modes_from_setting(settings.get(keys::NOTES_MODES));
    // Phase 5: the tabs, pane sizes and note positions of the last run, and the wall clock.
    crate::shell::restore(&mut app, &settings);
    app.shell.clock = crate::shell::Clock::system(setup.wall_base as i64);
    let mut screen = Terminal::new(CrosstermBackend::new(io::stdout()))?;
    signal_thread(events_tx.clone())?;
    if ask_terminal.is_none() {
        input_thread(events_tx.clone(), None);
    }
    clipboard::spawn(clipboard_rx, events_tx.clone());
    // The code-block grammars are read while the first screens are drawn, not on the frame
    // that first shows a code block.
    std::thread::spawn(raven_core::editor::highlight::warm);

    let mut stats = Stats::default();
    let mut pending = app.init();
    pending.extend(app.start_sync(setup));
    let mut attached = true;
    let mut shown_title: Option<String> = None;
    'run: loop {
        for command in pending.drain(..) {
            let command = match lens.as_mut() {
                Some(lens) => match lens.command(command, &events_tx) {
                    Some(command) => command,
                    None => continue,
                },
                None => command,
            };
            match command {
                Command::Store(request) => {
                    if store_tx.send(request).is_err() {
                        app.fatal.get_or_insert_with(|| "the store stopped".to_owned());
                        break 'run;
                    }
                }
                // The thread ends only when this sender is dropped, and it survives its own
                // panics, so the send does not fail; if it ever did, the notes still work.
                Command::Index(request) => drop(index_tx.send(request)),
                // Like the index thread: derived data, and the thread outlives its own panics.
                Command::Graph(request) => drop(graph_tx.send(request)),
                Command::OpenUrl(url) => {
                    if opener.open(&url).is_err() {
                        let failed = raven_core::share_links::LINK_OPEN_FAILED.to_owned();
                        let _ = events_tx.send(Event::Notice(failed));
                    }
                }
                Command::Copy(text) => match config.clipboard {
                    clipboard::Mode::System => drop(clipboard_tx.send(clipboard::Request::Copy(text))),
                    // Written here, between frames, so it cannot land inside one.
                    clipboard::Mode::Osc52 => {
                        let mut out = io::stdout();
                        let _ = out.write_all(osc52.copy(text).as_bytes()).and_then(|()| out.flush());
                    }
                },
                Command::ReadClipboard => match config.clipboard {
                    clipboard::Mode::System => drop(clipboard_tx.send(clipboard::Request::Read)),
                    // A terminal does not hand its clipboard back: the last copy of this run.
                    clipboard::Mode::Osc52 => drop(events_tx.send(osc52.read())),
                },
                Command::SaveSetting { key, value } => {
                    if settings.set(key, value)
                        && let Err(error) = settings.save()
                    {
                        app.notice = Some(format!("settings.json was not saved: {error}"));
                    }
                }
                Command::RemoveSetting { key } => {
                    if settings.remove(key)
                        && let Err(error) = settings.save()
                    {
                        app.notice = Some(format!("settings.json was not saved: {error}"));
                    }
                }
                Command::SaveToken(token) => {
                    let saved = tokens.save(&token).map_err(|error| error.to_string());
                    if saved.is_ok() {
                        remote.send(crate::remote_worker::RemoteRequest::SetToken(token.clone()));
                        let _ = sync_tx.send(SyncRequest::SetToken(token));
                    }
                    let _ = events_tx.send(Event::Sync(SyncEvent::TokenSaved(saved)));
                }
                // A sync thread that is gone leaves the notes local; nothing to do about it here.
                Command::Sync(request) => {
                    // The remote thread talks to the server sync talks to.
                    if let SyncRequest::SetServer(server) = &request {
                        remote.send(crate::remote_worker::RemoteRequest::SetServer(server.clone()));
                    }
                    drop(sync_tx.send(request));
                }
                Command::Remote(request) => remote.send(request),
                Command::Refine(request) => match request {
                    RefineRequest::Run(work) => refiner.run(work),
                    RefineRequest::Cancel(run) => refiner.cancel(run),
                    RefineRequest::SaveKey(key) => {
                        let saved = refine_keys.save(&key).map_err(|error| error.to_string());
                        if saved.is_ok() {
                            refiner.set_key(key);
                        }
                        let _ = events_tx.send(Event::Refine(RefineEvent::KeySaved(saved)));
                    }
                    RefineRequest::RemoveKey => {
                        let removed = refine_keys.save(&Secret::default()).map_err(|error| error.to_string());
                        if removed.is_ok() {
                            refiner.set_key(Secret::default());
                        }
                        let _ = events_tx.send(Event::Refine(RefineEvent::KeyRemoved(removed)));
                    }
                },
                Command::Export(request) => drop(export_tx.send(request)),
                // Derived data again: without the thread the notes still work.
                Command::Files(request) => drop(files_tx.send(request)),
                Command::Quit => break 'run,
            }
        }

        if attached && (app.needs_draw() || lens.as_ref().is_some_and(|lens| lens.needs_draw())) {
            let began = Instant::now();
            let drawn = match lens.as_mut() {
                Some(lens) => screen.draw(|frame| lens.view(&mut app, frame)).map(drop),
                None => screen.draw(|frame| app.view(frame)).map(drop),
            };
            if drawn.is_err() {
                // The terminal went away under us: save and leave.
                attached = false;
                pending = app.quit();
                continue;
            }
            let took = began.elapsed().as_secs_f64() * 1000.0;
            let since_launch = config.started.elapsed().as_secs_f64() * 1000.0;
            stats.frames += 1;
            stats.draw_total_ms += took;
            stats.draw_max_ms = stats.draw_max_ms.max(took);
            stats.first_frame_ms.get_or_insert(since_launch);
            // What the frame lacked (a picture, a PDF's text) is asked of the files thread.
            for request in app.attach.take_wanted() {
                let _ = files_tx.send(request);
            }
            // The first frame is on screen: now the terminal is asked about its graphics, and
            // the input thread starts by reading the answers.
            if let Some(env) = ask_terminal.take() {
                let mut out = io::stdout();
                let _ = out.write_all(probe::query(&env).as_bytes()).and_then(|()| out.flush());
                input_thread(events_tx.clone(), Some(env));
            }
            if app.loaded {
                stats.first_listed_frame_ms.get_or_insert(since_launch);
            }
            // S10: the title follows the active tab; written only when it changes.
            let title = app.window_title();
            if shown_title.as_deref() != Some(title.as_str()) {
                let mut out = io::stdout();
                let _ = out.write_all(terminal::title_sequence(&title).as_bytes()).and_then(|()| out.flush());
                shown_title = Some(title);
            }
        }

        let now = || config.started.elapsed().as_millis() as u64;
        let deadline =
            [app.next_deadline(), lens.as_ref().and_then(|lens| lens.deadline())].into_iter().flatten().min();
        let Some(event) = next_event(&events, deadline.map(|deadline| deadline.saturating_sub(now()))) else {
            break;
        };
        let mut handle = |app: &mut App, event: Event| match lens.as_mut() {
            Some(lens) => lens.event(app, event, now()),
            None => handle(app, event, now(), config.force_panic),
        };
        pending = handle(&mut app, event);
        // Whatever else is already waiting (a held key, a burst of mouse reports) is handled
        // before the next frame, so a slow terminal skips frames instead of falling behind.
        while let Ok(event) = events.try_recv() {
            pending.extend(handle(&mut app, event));
        }
    }

    if let Some(lens) = lens.as_mut() {
        lens.finish();
    }
    drop(guard);
    // Closing the request channel lets the store finish every write it was sent, then end.
    drop(store_tx);
    let unsaved = store.join().unwrap_or_else(|_| Some("the store thread panicked".to_owned()));
    // After the store, so the last connection to close is the one that folds the write-ahead
    // log back into the database file.
    drop(sync_tx);
    sync.stop();
    // A refine still on the network is told to stop; its thread is not waited for.
    refiner.cancel_all();
    if let Some(path) = &config.stats_file {
        std::fs::write(path, stats.to_json())
            .with_context(|| format!("could not write {}", path.display()))?;
    }
    if let Some(error) = app.fatal.take() {
        bail!(error);
    }
    if let Some(error) = unsaved {
        bail!("the last changes were not saved: {error}");
    }
    Ok(())
}

fn handle(app: &mut App, event: Event, now: u64, force_panic: bool) -> Vec<Command> {
    if force_panic
        && let Event::Key(key) = &event
        && key.code == KeyCode::F(12)
        && key.kind != KeyEventKind::Release
    {
        panic!("forced panic (RAVEN_TUI_FORCE_PANIC=1 and F12)");
    }
    app.update(event, now)
}

/// Blocks until something happens; a deadline that passes first comes back as a tick.
fn next_event(events: &Receiver<Event>, wait_ms: Option<u64>) -> Option<Event> {
    match wait_ms {
        None => events.recv().ok(),
        Some(wait) => match events.recv_timeout(Duration::from_millis(wait)) {
            Ok(event) => Some(event),
            Err(RecvTimeoutError::Timeout) => Some(Event::Tick),
            Err(RecvTimeoutError::Disconnected) => None,
        },
    }
}
