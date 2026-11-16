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
use raven_net::Policy;
use raven_store::state::keys;
use raven_store::{DataDir, Secret, SettingsFile, State};

use crate::app::App;
use crate::attach::probe::{self, ImagesMode};
use crate::attach::worker::{self as files_worker, FilesEvent, FilesRequest};
use crate::clipboard;
use crate::event::{Command, Event, StoreRequest, SyncRequest};
use crate::export_worker::{self, Printer};
use crate::graph::worker::{self as graph_worker, GraphRequest};
use crate::index_worker::{self, IndexRequest};
use crate::refine_worker;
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
    /// What the start already has to say (the move from the v1 folder), for the status row.
    pub notice: Option<String>,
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
    /// `RAVEN_TEST_OPENAI_URL`: a loopback server that stands in for OpenAI.
    pub test_openai_url: Option<String>,
    /// `OPENAI_API_KEY`: wins for this run and is never written.
    pub env_openai_key: Option<Secret>,
}

impl NetConfig {
    /// Reads the environment. A pinned test server — ours or the one standing in for
    /// OpenAI — turns the loopback guard on by itself: a run that names either can reach
    /// nothing else, so neither the production server nor `api.openai.com`.
    pub fn from_env(var: impl Fn(&str) -> Option<String>) -> Self {
        let test_api_url = var("RAVEN_TEST_API_URL");
        let test_openai_url = var(raven_net::refine::TEST_URL_ENV);
        let pinned = test_api_url.is_some() || test_openai_url.is_some();
        let policy = if pinned { Policy::LoopbackOnly } else { Policy::from_env() };
        Self {
            test_api_url,
            env_api_url: var("RAVEN_API_URL"),
            env_token: var("RAVEN_API_TOKEN").map(Secret::new).filter(|token| !token.is_empty()),
            policy,
            test_openai_url,
            env_openai_key: var(raven_net::refine::KEY_ENV).map(Secret::new).filter(|key| !key.is_empty()),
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
    /// The last `:settings` reload: reading, parsing and applying settings.toml.
    pub reload_ms: Option<f64>,
}

impl Stats {
    fn to_json(&self) -> String {
        serde_json::json!({
            "frames": self.frames,
            "firstFrameMs": self.first_frame_ms,
            "firstListedFrameMs": self.first_listed_frame_ms,
            "drawTotalMs": self.draw_total_ms,
            "drawMaxMs": self.draw_max_ms,
            "reloadMs": self.reload_ms,
        })
        .to_string()
    }
}

/// Lets the UI thread take the terminal's input away from the input thread while another
/// program (the editor of `:settings`) reads it, and give it back after. Without it the thread,
/// blocked reading the terminal, would race the editor for every key.
#[derive(Clone)]
struct InputControl {
    shared: std::sync::Arc<(std::sync::Mutex<InputState>, std::sync::Condvar)>,
    /// One byte here wakes the thread from its wait on the terminal.
    wake: std::sync::Arc<std::os::unix::net::UnixStream>,
    waker: std::sync::Arc<std::os::unix::net::UnixStream>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum InputState {
    Run,
    /// Asked to stop reading.
    Pause,
    /// Not reading until told to run.
    Paused,
}

impl InputControl {
    fn new() -> io::Result<Self> {
        let (wake, waker) = std::os::unix::net::UnixStream::pair()?;
        // A resize reaches crossterm as a signal, not as input on the terminal: it wakes the
        // wait too, and the loop hands crossterm its turn.
        signal_hook::low_level::pipe::register(signal_hook::consts::SIGWINCH, waker.try_clone()?)?;
        Ok(Self {
            shared: std::sync::Arc::new((std::sync::Mutex::new(InputState::Run), std::sync::Condvar::new())),
            wake: std::sync::Arc::new(wake),
            waker: std::sync::Arc::new(waker),
        })
    }

    fn set(&self, state: InputState) {
        let (lock, changed) = &*self.shared;
        *lock.lock().expect("input state lock") = state;
        changed.notify_all();
    }

    /// Stops the thread reading and waits (at most a second) until it has.
    fn pause(&self) {
        self.set(InputState::Pause);
        let _ = (&*self.waker).write_all(&[1]);
        let (lock, changed) = &*self.shared;
        let guard = lock.lock().expect("input state lock");
        let _ = changed
            .wait_timeout_while(guard, Duration::from_secs(1), |state| *state != InputState::Paused)
            .expect("input state lock");
    }

    fn resume(&self) {
        self.set(InputState::Run);
    }

    /// On the input thread: blocks until the terminal has input (true), or a resize or a pause
    /// that has ended woke it (false).
    fn wait_for_input(&self) -> bool {
        use rustix::event::{PollFd, PollFlags, poll};
        use std::io::Read as _;
        let stdin = rustix::stdio::stdin();
        loop {
            let mut fds = [PollFd::new(&stdin, PollFlags::IN), PollFd::new(&*self.wake, PollFlags::IN)];
            match poll(&mut fds, None) {
                Ok(_) => {}
                Err(rustix::io::Errno::INTR) => continue,
                // Polling failed: fall back to a blocking read, as before.
                Err(_) => return true,
            }
            let woken = !fds[1].revents().is_empty();
            let input = !fds[0].revents().is_empty();
            if !woken {
                return input;
            }
            let _ = (&*self.wake).read(&mut [0u8; 16]);
            let (lock, changed) = &*self.shared;
            let mut state = lock.lock().expect("input state lock");
            if *state == InputState::Pause {
                *state = InputState::Paused;
                changed.notify_all();
                drop(changed.wait_while(state, |state| *state != InputState::Run).expect("input state lock"));
            }
            // Woken by a resize (or a pause that has ended): crossterm looks for what it has.
            return false;
        }
    }
}

/// Starts the input thread. With `ask` it first reads what the terminal answers about its
/// graphics (`attach::probe`, at most 150 ms, after the first frame) and reports that; keys
/// typed meanwhile are handed on as keys.
fn input_thread(events: Sender<Event>, ask: Option<probe::Env>, control: InputControl) {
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
                // Waiting on the terminal and the control's wake-up at once: `:settings` can
                // take the input away without a key being lost to this thread. Anything
                // crossterm has already buffered is read before waiting again.
                if !crossterm::event::poll(Duration::ZERO).unwrap_or(false) && !control.wait_for_input() {
                    continue;
                }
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
/// `RAVEN_TUI_STDERR_PROBE=<text>`: written to stderr from another thread shortly after start
/// (the pty test that stderr never reaches the screen).
pub const STDERR_PROBE_ENV: &str = "RAVEN_TUI_STDERR_PROBE";

pub fn run(config: Config) -> anyhow::Result<()> {
    config.data.create()?;
    // Any number of apps may run on one data dir (owner 2026-11-16); the note open in an editor
    // is one app's alone (`notelock`), and one app syncs (`sync_worker`).
    crate::notelock::init(config.data.locks_dir());
    crate::sync::set_kick_path(config.data.locks_dir().join("sync-kick"));
    // SQLite gives the database the umask's mode, and its -wal / -shm the database's: an empty
    // owner-only file first makes all three 0600 (v2 plan §4).
    raven_store::fsx::create_owner_only(&config.data.db_path(), b"")?;
    config.data.secure_db_files().context("could not narrow the database to its owner")?;
    // What raven remembers by itself. A file that cannot be read must not keep the notes out
    // of reach.
    let (mut settings, state_error) = match State::load(&config.data.state_path()) {
        Ok(state) => (state, None),
        Err(error) => (State::in_memory(), Some(format!("state.json was not read: {error}"))),
    };

    // What the owner set (settings.toml), with the environment applied (plan §4).
    let net = &config.net;
    let settings_env = crate::settings::SettingsEnv {
        test_api_url: net.test_api_url.clone(),
        env_api_url: net.env_api_url.clone(),
        env_token: net.env_token.clone(),
        dev: config.data.is_dev(),
        env_openai_key: net.env_openai_key.clone(),
    };
    let (mut settings_file, settings_notices) = match SettingsFile::open(&config.data.settings_path()) {
        Ok((file, loaded)) => (file, loaded.notices),
        Err(error) => (
            SettingsFile::in_memory(raven_store::Settings::default()),
            vec![crate::settings::read_failed(&error)],
        ),
    };
    let effective = settings_env.effective(settings_file.current());
    let line_numbers = effective.line_numbers.clone();
    let icons = effective.icons;
    let setup = Setup {
        server: effective.server.clone(),
        default_server: effective.default_server.clone(),
        pinned: net.test_api_url.is_some(),
        dev: config.data.is_dev(),
        token: effective.token.clone(),
        token_from_env: effective.token_from_env,
        wall_base: wall_millis().saturating_sub(config.started.elapsed().as_millis() as u64),
    };

    // ✦ refine's OpenAI key, model and effort: settings.toml, `OPENAI_API_KEY` winning for the
    // run (never written).
    let refine_setup =
        crate::refine::Setup { config: effective.refine.clone(), from_env: effective.refine_key_from_env };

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
            token: effective.token.clone(),
            leader: Some((config.data.sync_lock_path(), config.data.sync_status_path())),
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
            api_base: raven_net::refine::api_base(net.test_openai_url.as_deref()),
            config: effective.refine.clone(),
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
    // RAVEN_TUI_IMAGES, then `[display] images`, then the choice "images: …" kept in state.json.
    let images_mode = config
        .images
        .as_deref()
        .and_then(ImagesMode::named)
        .or(effective.images)
        .or_else(|| settings.get_str(probe::MODE_KEY).and_then(ImagesMode::named))
        .unwrap_or_default();
    let graphics_cache = settings.get(probe::CACHE_KEY).cloned();
    // Inside tmux with passthrough on, the terminal outside it (V6); else what this terminal
    // answered in an earlier run.
    let window_cell = probe::cell_from_window();
    let known_graphics = config
        .graphics
        .through_tmux(window_cell.unwrap_or(probe::DEFAULT_CELL))
        .or_else(|| probe::cached(graphics_cache.as_ref(), &config.graphics.id));
    let mut ask_terminal =
        (images_mode == ImagesMode::Auto && known_graphics.is_none() && config.graphics.asks())
            .then(|| config.graphics.clone());
    let attach_setup = crate::attach::Setup {
        mode: images_mode,
        probe: known_graphics.or_else(|| window_cell.map(|cell| probe::Probe { cell, ..Default::default() })),
        terminal: config.graphics.id.clone(),
        cache: graphics_cache,
        save_dir: export_dir.clone(),
        text_sizing: std::env::var(probe::TEXT_SIZING_ENV).ok().and_then(|value| match value.as_str() {
            "on" | "1" => Some(true),
            "off" | "0" => Some(false),
            _ => None,
        }),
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
    terminal::set_stderr_log(config.data.stderr_log_path());
    let guard = terminal::enter(config.enhanced_keys).context("could not take over the terminal")?;
    // Tests: something written to stderr from another thread while the app runs (what AppKit's
    // NSLog does from the clipboard) must land in the log, never on the screen.
    if let Some(probe) = std::env::var_os(STDERR_PROBE_ENV) {
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(400));
            eprintln!("{}", probe.to_string_lossy());
        });
    }
    let size = crossterm::terminal::size().unwrap_or((80, 24));
    let mut app = App::new(config.theme.clone(), size);
    crate::graph::configure(&mut app, &settings_file.current().graph);
    let notices: Vec<String> =
        config.notice.clone().into_iter().chain(settings_notices).chain(state_error).collect();
    app.notice = crate::settings::notice(&notices);
    crate::refine::start(&mut app, refine_setup);
    crate::vim_editor::set_line_numbers(&mut app, &line_numbers);
    // This is the thread that draws: the icons are its own (`raven_core::icons`).
    crate::settings::set_icons(&mut app, icons);
    app.export.dir = export_dir;
    crate::attach::start(&mut app, attach_setup);
    crate::attach::set_passthrough(&mut app, config.graphics.passthrough);
    crate::attach::apply_display(&mut app, &settings_file.current().display);
    app.modes = crate::screens::note::modes_from_setting(settings.get(keys::NOTES_MODES));
    crate::screens::list::restore_folds(&mut app, settings.get(keys::LIST_FOLDS));
    // Phase 5: the tabs, pane sizes and note positions of the last run, and the wall clock.
    crate::shell::restore(&mut app, &settings);
    app.shell.clock = crate::shell::Clock::system(setup.wall_base as i64);
    let mut screen = Terminal::new(CrosstermBackend::new(io::stdout()))?;
    signal_thread(events_tx.clone())?;
    let input_control = InputControl::new().context("could not set up the input thread")?;
    if ask_terminal.is_none() {
        input_thread(events_tx.clone(), None, input_control.clone());
    }
    clipboard::spawn(
        clipboard_rx,
        events_tx.clone(),
        clipboard::Backend::detect(std::env::var_os("PATH")),
        clipboard::terminal_takes_osc52(|name| std::env::var(name).ok()),
    );
    // The code-block grammars are read while the first screens are drawn, not on the frame
    // that first shows a code block.
    std::thread::spawn(raven_core::editor::highlight::warm);

    let mut stats = Stats::default();
    let mut pending = app.init();
    pending.extend(app.start_sync(setup));
    let mut attached = true;
    let mut shown_title: Option<String> = None;
    let mut shown_shape: Option<crate::vim_editor::CursorShape> = None;
    // Commands that carrying out a command produced (a reload after `:settings`).
    let mut pending_after: Vec<Command> = Vec::new();
    'run: loop {
        for command in pending.drain(..) {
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
                    // The system clipboard, and OSC 52 as well: the terminal puts it on the
                    // clipboard of the machine in front of you (over ssh too; Ghostty, kitty,
                    // WezTerm and iTerm2 take it).
                    clipboard::Mode::System => {
                        let mut out = io::stdout();
                        let _ = out.write_all(clipboard::osc52(&text).as_bytes()).and_then(|()| out.flush());
                        drop(clipboard_tx.send(clipboard::Request::Copy(text)));
                    }
                    // Written here, between frames, so it cannot land inside one.
                    clipboard::Mode::Osc52 => {
                        let mut out = io::stdout();
                        let _ = out.write_all(osc52.copy(text).as_bytes()).and_then(|()| out.flush());
                    }
                },
                // `:suspend`: job control; the terminal is given back meanwhile.
                Command::Suspend => {
                    input_control.pause();
                    let _ = terminal::suspended(config.enhanced_keys, || {
                        let _ = signal_hook::low_level::raise(signal_hook::consts::SIGTSTP);
                    });
                    input_control.resume();
                    let _ = screen.clear();
                    app.request_draw();
                }
                Command::RefreshClipboard => {
                    if config.clipboard == clipboard::Mode::System {
                        let _ = clipboard_tx.send(clipboard::Request::Refresh);
                    }
                }
                Command::ReadClipboard => match config.clipboard {
                    clipboard::Mode::System => drop(clipboard_tx.send(clipboard::Request::Read)),
                    // A terminal does not hand its clipboard back: the last copy of this run.
                    clipboard::Mode::Osc52 => drop(events_tx.send(osc52.read())),
                },
                Command::SaveSetting { key, value } => {
                    // Several apps share state.json: each writes its key into the file as it is.
                    settings.refresh();
                    if settings.set(key, value)
                        && let Err(error) = settings.save()
                    {
                        app.notice = Some(format!("state.json was not saved: {error}"));
                    }
                }
                Command::RemoveSetting { key } => {
                    settings.refresh();
                    if settings.remove(key)
                        && let Err(error) = settings.save()
                    {
                        app.notice = Some(format!("state.json was not saved: {error}"));
                    }
                }
                // `:settings`: the shell's screen back for the editor, then ours again, and the
                // file read and applied (a new server or token restarts sync).
                Command::EditSettings => {
                    let editor = crate::settings::editor_command(|name| {
                        std::env::var(name).ok().filter(|value| !value.is_empty())
                    });
                    let path = settings_file.path().to_path_buf();
                    input_control.pause();
                    let ran = terminal::suspended(config.enhanced_keys, || {
                        crate::settings::run_editor(&editor, &path)
                    });
                    input_control.resume();
                    let _ = screen.clear();
                    match ran {
                        Ok(Ok(_)) => {
                            let began = Instant::now();
                            let applied =
                                crate::settings::reload(&mut app, &mut settings_file, &settings_env);
                            stats.reload_ms = Some(began.elapsed().as_secs_f64() * 1000.0);
                            pending_after.extend(applied);
                        }
                        Ok(Err(error)) | Err(error) => {
                            app.notice = Some(format!("{} did not start: {error}", editor.join(" ")));
                        }
                    }
                    app.request_draw();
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
                Command::Refine(request) => refiner.handle(request),
                Command::Export(request) => drop(export_tx.send(request)),
                // Derived data again: without the thread the notes still work.
                Command::Files(request) => drop(files_tx.send(request)),
                Command::Quit => break 'run,
            }
        }
        if !pending_after.is_empty() {
            pending = std::mem::take(&mut pending_after);
            continue;
        }

        if attached && app.needs_draw() {
            if std::mem::take(&mut app.clear_screen) {
                let _ = screen.clear();
            }
            let began = Instant::now();
            if screen.draw(|frame| app.view(frame)).is_err() {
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
                input_thread(events_tx.clone(), Some(env), input_control.clone());
            }
            if app.loaded {
                stats.first_listed_frame_ms.get_or_insert(since_launch);
            }
            // v2 §2: the cursor's shape follows the vim mode (DECSCUSR), written when it changes.
            let shape = crate::vim_editor::cursor_shape(&app);
            if shown_shape != Some(shape) {
                let mut out = io::stdout();
                let _ = out.write_all(shape.sequence().as_bytes()).and_then(|()| out.flush());
                shown_shape = Some(shape);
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
        let Some(event) =
            next_event(&events, app.next_deadline().map(|deadline| deadline.saturating_sub(now())))
        else {
            break;
        };
        pending = handle(&mut app, event, now(), config.force_panic);
        // Whatever else is already waiting (a held key, a burst of mouse reports) is handled
        // before the next frame, so a slow terminal skips frames instead of falling behind.
        while let Ok(event) = events.try_recv() {
            pending.extend(handle(&mut app, event, now(), config.force_panic));
        }
    }

    drop(guard);
    // A Quick Look window this run opened is not left behind (V6).
    files_worker::close_quick_look_now();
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
