//! Drives the real `App` the way the runtime does, without a terminal or threads: events go in,
//! the commands that come out are carried out against a real store in a temp data dir, and the
//! clock only moves when a test moves it.

#![allow(dead_code)]

mod graph;

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers, MouseButton, MouseEvent, MouseEventKind};
use ratatui::Terminal;
use ratatui::backend::TestBackend;
use ratatui::layout::Position;
use raven_net::{ApiClient, Engine, HttpClient, Policy};
use raven_store::state::keys as setting_keys;
use raven_store::{BlobDir, NoteWrite, Secret, SettingsFile, State, Store};
use raven_testkit::{FakeApi, FakeOpenAi, TempData, screen};
use raven_tui::attach::worker::{self as files_worker, FilesRequest, Pictures};
use raven_tui::export_worker::{self, ExportEvent, Opener, Printer};
use raven_tui::graph::worker::{self as graph_worker, GraphRequest};
use raven_tui::index_worker::{self, IndexRequest};
use raven_tui::refine_worker::{self, RefineRequest};
use raven_tui::sync::Setup;
use raven_tui::theme::Theme;
use raven_tui::{App, Command, Event, StoreRequest, SyncRequest, store_worker, sync_worker};

/// ✦ refine as the runtime sets it up: settings.toml (when there is one) with `env_key`
/// (`OPENAI_API_KEY`) winning.
fn refine_setup(settings: &std::path::Path, env_key: Option<Secret>) -> raven_tui::refine::Setup {
    let text = std::fs::read_to_string(settings).unwrap_or_default();
    let saved = raven_store::settings::parse(&text).map(|parsed| parsed.settings).unwrap_or_default();
    let env = raven_tui::settings::SettingsEnv { env_openai_key: env_key, ..Default::default() };
    let effective = env.effective(&saved);
    raven_tui::refine::Setup { config: effective.refine, from_env: effective.refine_key_from_env }
}

/// A scripted `$EDITOR`: what it does to the file it is given.
pub type Editor = Box<dyn FnMut(&std::path::Path)>;

/// The app clock's zero on the wall clock, for "synced · 2m ago".
pub const WALL_BASE: u64 = 1_763_000_000_000;

/// How a run reaches its server — what the runtime reads from the environment.
#[derive(Clone, Debug, Default)]
pub struct Env {
    /// `RAVEN_TEST_API_URL`.
    pub test_api_url: Option<String>,
    /// `RAVEN_API_URL`.
    pub api_url: Option<String>,
    /// `RAVEN_API_TOKEN`.
    pub api_token: Option<String>,
    /// `IS_DEV=true`. (The harness keeps its file names; the pty suite checks the dev ones.)
    pub is_dev: bool,
}

impl Env {
    /// Pinned to the fake API, as every run that boots the app under test is.
    pub fn pinned(api: &FakeApi) -> Self {
        Self { test_api_url: Some(api.url()), ..Self::default() }
    }

    /// The fake API as the build's server, not pinned: settings may point the app elsewhere
    /// (the loopback guard still holds).
    pub fn server(api: &FakeApi) -> Self {
        Self { api_url: Some(api.url()), ..Self::default() }
    }
}

/// The sync worker's half, run inline: one request at a time, to completion.
struct Net {
    engine: Engine,
    runtime: tokio::runtime::Runtime,
}

/// A store clock that moves one second per call, so every write gets its own timestamp.
/// The store's clock: one second per write from the wall clock's base, counted per test (each
/// test runs on a thread of its own), so the times the list shows are the same in every run
/// whatever the other tests do.
fn store_clock() -> i64 {
    STORE_NOW.with(|now| {
        let at = now.get();
        now.set(at + 1000);
        at
    })
}

thread_local! {
    static STORE_NOW: std::cell::Cell<i64> = const { std::cell::Cell::new(WALL_BASE as i64) };
}

/// A picture as the clipboard holds it: width, height, RGBA.
pub type Rgba = (u32, u32, Vec<u8>);

/// The picture clipboard of a test: nothing leaves the process.
#[derive(Clone, Default)]
pub struct Clipboard {
    /// What "paste image" finds.
    pub holds: std::sync::Arc<std::sync::Mutex<Option<Rgba>>>,
    /// Every picture "copy image" put on it, in order.
    pub copied: std::sync::Arc<std::sync::Mutex<Vec<Rgba>>>,
}

impl Pictures for Clipboard {
    fn get(&mut self) -> Option<Rgba> {
        self.holds.lock().expect("clipboard lock").clone()
    }

    fn set(&mut self, width: u32, height: u32, rgba: Vec<u8>) -> Result<(), String> {
        self.copied.lock().expect("clipboard lock").push((width, height, rgba));
        Ok(())
    }
}

pub struct Harness {
    pub app: App,
    pub store: Store,
    pub data: TempData,
    /// The paused clock, in milliseconds.
    pub now: u64,
    /// `settings.toml` as the runtime holds it, once [`Harness::connect`] has read it, and the
    /// environment it is applied under.
    settings_file: Option<(SettingsFile, raven_tui::settings::SettingsEnv)>,
    /// What "the editor" does to settings.toml when the app asks for it (`:settings`, F2).
    pub editor: Option<Editor>,
    /// How many times the app asked for the editor.
    pub edits: usize,
    /// Every request the app sent to the store, in order.
    pub sent: Vec<StoreRequest>,
    /// The index thread's state. Its requests are answered at once, in order.
    pub index: index_worker::Worker,
    /// While set, requests to the index wait here instead, until [`Harness::answer_index`]: the
    /// index thread being busy.
    pub index_held: Option<Vec<IndexRequest>>,
    /// While set, the store's `Save` requests wait here, until [`Harness::answer_saves`]: a save
    /// on its way to the store thread (P11, the unfocused pane's deletion race).
    pub saves_held: Option<Vec<StoreRequest>>,
    /// Every setting the app asked to keep, in order.
    pub settings: Vec<(&'static str, serde_json::Value)>,
    /// Every request the app sent to the sync worker, in order.
    pub sync_sent: Vec<SyncRequest>,
    /// The engine and its client, once [`Harness::connect`] has started sync.
    net: Option<Net>,
    /// The graph thread's state (phase 7). Its requests are answered at once, and the layout
    /// is stepped until it rests — what the thread does over a second, without the waiting.
    pub graph: graph_worker::Worker,
    /// Every request the app sent to the graph thread, in order.
    pub graph_sent: Vec<GraphRequest>,
    /// Every address the app asked the system to open. Nothing is opened.
    pub opened: Vec<String>,
    /// Every text the app put on the clipboard.
    pub copied: Vec<String>,
    /// What a clipboard read answers.
    pub clipboard: Option<String>,
    pub quit: bool,
    /// How many frames were drawn because the app asked for one.
    pub frames: usize,
    /// The refine thread, once [`Harness::connect_refine`] has started it, and what it reports.
    refiner: Option<refine_worker::Handle>,
    refine_events: (crossbeam_channel::Sender<Event>, crossbeam_channel::Receiver<Event>),
    /// Every request the app made of refine, in order.
    pub refine_sent: Vec<RefineRequest>,
    /// What "export pdf…" prints and opens with: nothing, unless a test says otherwise.
    pub printer: Printer,
    /// What became of every export, in order.
    pub exports: Vec<ExportEvent>,
    /// The files thread's state (phase 8). Its requests are answered at once, on the test's
    /// own store connection.
    pub files: files_worker::Worker,
    /// Every request the app sent to the files thread, in order.
    pub files_sent: Vec<FilesRequest>,
    /// The picture clipboard: what a paste finds on it, and what was copied to it.
    pub pictures: Clipboard,
    /// Every request the app sent to the remote thread (phase 9), in order. They are carried out
    /// at once on the sync engine's own client (same server, token and loopback guard).
    pub remote_sent: Vec<raven_tui::remote_worker::RemoteRequest>,
    terminal: Terminal<TestBackend>,
    /// `:suspend` asked for job control this many times.
    pub suspended: usize,
}

impl Harness {
    /// The app at launch on an empty data dir.
    pub fn new(width: u16, height: u16) -> Self {
        Self::with_notes(width, height, &[])
    }

    /// The app at launch on a data dir that already holds these `(title, text)` notes.
    pub fn with_notes(width: u16, height: u16, notes: &[(&str, &str)]) -> Self {
        let data = TempData::new();
        // A fresh data dir starts the store's clock again (`relaunch` carries on with it).
        STORE_NOW.with(|now| now.set(WALL_BASE as i64));
        let mut store = Store::open(&data.db_path()).expect("the store opens");
        store.set_clock(store_clock);
        for (title, text) in notes {
            let write = NoteWrite { title: Some((*title).to_owned()), ..NoteWrite::content(*text) };
            store.create_note(&write).expect("a note is created");
        }
        Self::launch(data, store, width, height)
    }

    /// Quits nothing and saves nothing: the same data dir, opened by a fresh app, as after a relaunch.
    pub fn relaunch(self) -> Self {
        let Self { data, store, app, .. } = self;
        drop(store);
        let (width, height) = app.size;
        let mut store = Store::open(&data.db_path()).expect("the store opens again");
        store.set_clock(store_clock);
        Self::launch(data, store, width, height)
    }

    fn launch(data: TempData, store: Store, width: u16, height: u16) -> Self {
        let mut app = App::new(Theme::truecolor(), (width, height));
        // What the runtime reads at launch for the shell: where notes were left, view modes.
        if let Ok(saved) = State::load(&data.path().join("state.json")) {
            raven_tui::shell::restore(&mut app, &saved);
            app.modes = raven_tui::screens::note::modes_from_setting(saved.get(setting_keys::NOTES_MODES));
        }
        // And `[graph]` of settings.toml, when the test wrote one.
        let toml = data.path().join("settings.toml");
        if toml.exists() {
            let (file, _) = SettingsFile::open(&toml).expect("settings.toml opens");
            raven_tui::graph::configure(&mut app, &file.current().graph);
        }
        // The wall clock stands still at the store clock's start, in UTC.
        app.shell.clock.wall_base = WALL_BASE as i64;
        let terminal = Terminal::new(TestBackend::new(width, height)).expect("a test terminal");
        // No desktop app and no browser, and the data dir as the home directory.
        let printer = Printer {
            desktop_bin: Some("none".to_owned()),
            opener: Opener::None,
            home: Some(data.path().to_path_buf()),
            path_var: None,
            cwd: data.path().to_path_buf(),
        };
        app.export.dir = printer.default_dir();
        // Phase 8: half-blocks at the default cell size, as a terminal that answered nothing;
        // what the last run kept in `settings.json` applies as at launch.
        let pictures = Clipboard::default();
        let files = files_worker::Worker::new(
            BlobDir::new(data.path().join("blobs")),
            printer.clone(),
            Box::new(pictures.clone()),
        );
        let saved = State::load(&data.path().join("state.json")).ok();
        let saved_str = |key: &str| saved.as_ref().and_then(|saved| saved.get_str(key)).map(str::to_owned);
        let mode = saved_str(raven_tui::attach::probe::MODE_KEY)
            .and_then(|name| raven_tui::attach::probe::ImagesMode::named(&name))
            .unwrap_or_default();
        raven_tui::attach::start(
            &mut app,
            raven_tui::attach::Setup {
                mode,
                probe: None,
                terminal: "test".to_owned(),
                cache: None,
                save_dir: printer.default_dir(),
                text_sizing: None,
            },
        );
        // At launch: the model, and whether settings.toml holds an OpenAI key.
        let setup = refine_setup(&data.path().join("settings.toml"), None);
        raven_tui::refine::start(&mut app, setup);
        let mut harness = Self {
            app,
            store,
            data,
            now: 0,
            settings_file: None,
            editor: None,
            edits: 0,
            suspended: 0,
            sent: Vec::new(),
            index: index_worker::Worker::new(),
            index_held: None,
            saves_held: None,
            settings: Vec::new(),
            sync_sent: Vec::new(),
            net: None,
            graph: graph_worker::Worker::new(),
            graph_sent: Vec::new(),
            opened: Vec::new(),
            copied: Vec::new(),
            clipboard: None,
            quit: false,
            frames: 0,
            refiner: None,
            refine_events: crossbeam_channel::unbounded(),
            refine_sent: Vec::new(),
            printer,
            exports: Vec::new(),
            files,
            files_sent: Vec::new(),
            pictures,
            remote_sent: Vec::new(),
            terminal,
        };
        let init = harness.app.init();
        harness.carry_out(init);
        harness
    }

    /// Carries out commands the way the runtime does; the store's answers go straight back in.
    fn carry_out(&mut self, commands: Vec<Command>) {
        let mut queue: std::collections::VecDeque<Command> = commands.into();
        while let Some(command) = queue.pop_front() {
            match command {
                Command::Store(request @ StoreRequest::Save { .. }) if self.saves_held.is_some() => {
                    self.sent.push(request.clone());
                    self.saves_held.get_or_insert_default().push(request);
                }
                Command::Store(request) => {
                    self.sent.push(request.clone());
                    for event in store_worker::handle(&mut self.store, request) {
                        queue.extend(self.app.update(Event::Store(event), self.now));
                    }
                }
                Command::Index(request) => match &mut self.index_held {
                    Some(held) => held.push(request),
                    None => {
                        let event = index_worker::answer(&mut self.index, request);
                        queue.extend(self.app.update(event, self.now));
                    }
                },
                Command::Graph(request) => {
                    self.graph_sent.push(request.clone());
                    for event in graph_worker::answer(&mut self.graph, request) {
                        queue.extend(self.app.update(event, self.now));
                    }
                    if let Some(frame) = self.graph.settle() {
                        queue.extend(self.app.update(Event::Graph(frame), self.now));
                    }
                }
                Command::OpenUrl(url) => self.opened.push(url),
                Command::Copy(text) => self.copied.push(text),
                Command::ReadClipboard => {
                    let text = self.clipboard.clone();
                    queue.extend(self.app.update(Event::Clipboard(text), self.now));
                }
                Command::RefreshClipboard => {
                    if let Some(text) = self.clipboard.clone() {
                        queue.extend(self.app.update(Event::Clipboard(Some(text)), self.now));
                    }
                }
                Command::SaveSetting { key, value } => {
                    let mut saved = self.saved_settings();
                    saved.set(key, value.clone());
                    saved.save().expect("settings.json is written");
                    self.settings.push((key, value));
                }
                Command::RemoveSetting { key } => {
                    let mut saved = self.saved_settings();
                    saved.remove(key);
                    saved.save().expect("settings.json is written");
                }
                // The runtime leaves the terminal to the editor, then reads the file again.
                Command::EditSettings => {
                    self.edits += 1;
                    let path = self.settings_path();
                    if let Some(editor) = &mut self.editor {
                        editor(&path);
                    }
                    let (file, env) = self.settings_file.get_or_insert_with(|| {
                        let (file, _) = SettingsFile::open(&path).expect("settings.toml opens");
                        (file, raven_tui::settings::SettingsEnv::default())
                    });
                    let applied = raven_tui::settings::reload(&mut self.app, file, env);
                    queue.extend(applied);
                }
                Command::Sync(request) => {
                    self.sync_sent.push(request.clone());
                    let Some(net) = &self.net else { continue };
                    let mut events = Vec::new();
                    net.runtime.block_on(sync_worker::handle(
                        &net.engine,
                        &mut self.store,
                        request,
                        &mut |event| {
                            events.push(event);
                        },
                    ));
                    for event in events {
                        queue.extend(self.app.update(Event::Sync(event), self.now));
                    }
                }
                Command::Refine(request) => {
                    self.refine_sent.push(request.clone());
                    if let Some(refiner) = &mut self.refiner {
                        refiner.handle(request);
                    }
                }
                Command::Export(request) => {
                    let event = export_worker::export(&self.printer, request);
                    self.exports.push(event.clone());
                    queue.extend(self.app.update(Event::Export(event), self.now));
                }
                Command::Files(request) => {
                    self.files_sent.push(request.clone());
                    for event in self.files.answer(&mut self.store, request) {
                        queue.extend(self.app.update(Event::Files(event), self.now));
                    }
                }
                Command::Remote(request) => {
                    self.remote_sent.push(request.clone());
                    let Some(net) = &self.net else { continue };
                    let blobs = BlobDir::new(self.data.path().join("blobs"));
                    let event = net.runtime.block_on(raven_tui::remote_worker::handle(
                        net.engine.api(),
                        &blobs,
                        request,
                    ));
                    if let Some(event) = event {
                        queue.extend(self.app.update(Event::Remote(event), self.now));
                    }
                }
                Command::Quit => self.quit = true,
                Command::Suspend => self.suspended += 1,
            }
        }
    }

    /// Sets `openai_api_key` in settings.toml, as `raven-tui settings set openai_api_key -` does.
    pub fn set_openai_key(&self, key: &str) {
        self.set_setting("openai_api_key", key);
    }

    /// Starts ✦ refine the way the runtime does at launch: the key comes from `env_key`
    /// (`OPENAI_API_KEY`) or settings.toml, the model and effort from settings.toml, and the
    /// real refine thread is started with the loopback guard on. `openai` is what
    /// `RAVEN_TEST_OPENAI_URL` names; without one the thread is left pointing at the real API,
    /// which the guard refuses. A later `:settings` reload keeps `env_key` winning.
    pub fn connect_refine(&mut self, openai: Option<&FakeOpenAi>, env_key: Option<&str>) {
        let url = openai.map(FakeOpenAi::url);
        self.connect_refine_to(url, env_key);
    }

    /// [`Harness::connect_refine`] with `RAVEN_TEST_OPENAI_URL` set to `url` (a loopback
    /// address nothing may answer on).
    pub fn connect_refine_at(&mut self, url: &str, env_key: Option<&str>) {
        self.connect_refine_to(Some(url.to_owned()), env_key);
    }

    fn connect_refine_to(&mut self, url: Option<String>, env_key: Option<&str>) {
        let env_key = env_key.map(Secret::new).filter(|key| !key.is_empty());
        let setup = refine_setup(&self.settings_path(), env_key.clone());
        let launch = refine_worker::Launch {
            policy: Policy::LoopbackOnly,
            api_base: raven_net::refine::api_base(url.as_deref()),
            config: setup.config.clone(),
        };
        self.refiner = Some(refine_worker::spawn(launch, self.refine_events.0.clone()));
        raven_tui::refine::start(&mut self.app, setup);
        let path = self.settings_path();
        let (_, env) = self.settings_file.get_or_insert_with(|| {
            let (file, _) = SettingsFile::open(&path).expect("settings.toml opens");
            (file, raven_tui::settings::SettingsEnv::default())
        });
        env.env_openai_key = env_key;
    }

    /// Takes what the refine thread has reported so far, without waiting.
    pub fn take_refine_events(&mut self) {
        while let Ok(event) = self.refine_events.1.try_recv() {
            self.event(event);
        }
    }

    /// Waits for the refine thread: its events are handled as they arrive until `done` holds.
    pub fn refine_until(&mut self, what: &str, done: impl Fn(&mut Self) -> bool) {
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(20);
        loop {
            self.take_refine_events();
            if done(self) {
                return;
            }
            assert!(std::time::Instant::now() < deadline, "timed out waiting for {what}:\n{}", self.screen());
            if let Ok(event) = self.refine_events.1.recv_timeout(std::time::Duration::from_millis(20)) {
                self.event(event);
            }
        }
    }

    /// `state.json` of this data dir, as it is on disk now.
    pub fn saved_settings(&self) -> State {
        State::load(&self.data.path().join("state.json")).expect("state.json is read")
    }

    /// `settings.toml` of this data dir.
    pub fn settings_path(&self) -> std::path::PathBuf {
        self.data.path().join("settings.toml")
    }

    /// Sets one key of settings.toml, as `raven-tui settings set` does.
    pub fn set_setting(&self, key: &str, value: &str) {
        raven_store::settings::set(&self.settings_path(), key, value).expect("settings.toml is written");
    }

    /// Starts sync the way the runtime does at launch: the server and the token are resolved
    /// from `env` and settings.toml, and the first run goes out. The
    /// loopback guard is on, as in every test.
    pub fn connect(&mut self, env: &Env) {
        let (file, _) = SettingsFile::open(&self.settings_path()).expect("settings.toml opens");
        let settings_env = raven_tui::settings::SettingsEnv {
            test_api_url: env.test_api_url.clone(),
            env_api_url: env.api_url.clone(),
            env_token: env.api_token.as_deref().map(Secret::new).filter(|token| !token.is_empty()),
            dev: env.is_dev,
            // What `connect_refine` was given, if it came first.
            env_openai_key: self.settings_file.as_ref().and_then(|(_, env)| env.env_openai_key.clone()),
        };
        let effective = settings_env.effective(file.current());
        self.settings_file = Some((file, settings_env));
        let setup = Setup {
            server: effective.server.clone(),
            default_server: effective.default_server.clone(),
            pinned: env.test_api_url.is_some(),
            dev: env.is_dev,
            token: effective.token.clone(),
            token_from_env: effective.token_from_env,
            wall_base: WALL_BASE,
        };
        let http = HttpClient::new(Policy::LoopbackOnly).expect("a client is built");
        let engine = Engine::new(
            ApiClient::new(http, &setup.server, effective.token),
            BlobDir::new(self.data.path().join("blobs")),
        );
        let runtime =
            tokio::runtime::Builder::new_current_thread().enable_all().build().expect("a runtime starts");
        self.net = Some(Net { engine, runtime });
        let commands = self.app.start_sync(setup);
        self.carry_out(commands);
    }

    /// Requests the app tried to send off this machine (the guard refused them).
    pub fn blocked(&self) -> Vec<String> {
        self.net.as_ref().map(|net| net.engine.api().http().blocked()).unwrap_or_default()
    }

    /// The token settings.toml holds now.
    pub fn stored_token(&self) -> Secret {
        let text = std::fs::read_to_string(self.settings_path()).unwrap_or_default();
        raven_store::settings::parse(&text).map(|parsed| parsed.settings.api_token).unwrap_or_default()
    }

    pub fn event(&mut self, event: Event) {
        let commands = self.app.update(event, self.now);
        self.carry_out(commands);
    }

    /// Runs a registered command by id, as a key or a menu would.
    pub fn run_command(&mut self, id: &str) {
        let commands = self.app.run_command(id);
        self.carry_out(commands);
    }

    /// Carries out commands a test got from the app itself (`App::ask_search`).
    pub fn run(&mut self, commands: Vec<Command>) {
        self.carry_out(commands);
    }

    /// From now on saves wait on their way to the store, until [`Harness::answer_saves`].
    #[allow(dead_code)]
    pub fn hold_saves(&mut self) {
        self.saves_held.get_or_insert_default();
    }

    /// The saves that waited reach the store, in order, and the next ones go straight there.
    #[allow(dead_code)]
    pub fn answer_saves(&mut self) {
        for request in self.saves_held.take().unwrap_or_default() {
            for event in store_worker::handle(&mut self.store, request) {
                self.event(Event::Store(event));
            }
        }
    }

    /// From now on the index thread is busy: its requests wait until [`Harness::answer_index`].
    pub fn hold_index(&mut self) {
        self.index_held.get_or_insert_default();
    }

    /// The index thread comes round: it answers what is still worth answering of what waited,
    /// the way the real thread does, and answers at once again from here on.
    pub fn answer_index(&mut self) {
        for request in index_worker::newest(self.index_held.take().unwrap_or_default()) {
            let event = index_worker::answer(&mut self.index, request);
            self.event(event);
        }
    }

    pub fn key(&mut self, code: KeyCode) {
        self.chord(code, KeyModifiers::NONE);
    }

    pub fn chord(&mut self, code: KeyCode, modifiers: KeyModifiers) {
        self.event(Event::Key(KeyEvent::new(code, modifiers)));
    }

    pub fn ctrl(&mut self, c: char) {
        self.chord(KeyCode::Char(c), KeyModifiers::CONTROL);
    }

    /// Types text one key at a time, Enter for each line break.
    pub fn type_text(&mut self, text: &str) {
        for c in text.chars() {
            match c {
                '\n' => self.key(KeyCode::Enter),
                c if c.is_uppercase() => self.chord(KeyCode::Char(c), KeyModifiers::SHIFT),
                c => self.key(KeyCode::Char(c)),
            }
        }
    }

    pub fn paste(&mut self, text: &str) {
        self.event(Event::Paste(text.to_owned()));
    }

    pub fn mouse(&mut self, kind: MouseEventKind, column: u16, row: u16) {
        self.event(Event::Mouse(MouseEvent { kind, column, row, modifiers: KeyModifiers::NONE }));
    }

    pub fn click(&mut self, column: u16, row: u16) {
        self.mouse(MouseEventKind::Down(MouseButton::Left), column, row);
        self.mouse(MouseEventKind::Up(MouseButton::Left), column, row);
    }

    pub fn drag(&mut self, from: (u16, u16), to: (u16, u16)) {
        self.mouse(MouseEventKind::Down(MouseButton::Left), from.0, from.1);
        self.mouse(MouseEventKind::Drag(MouseButton::Left), to.0, to.1);
        self.mouse(MouseEventKind::Up(MouseButton::Left), to.0, to.1);
    }

    pub fn resize(&mut self, width: u16, height: u16) {
        self.terminal.backend_mut().resize(width, height);
        self.event(Event::Resize(width, height));
    }

    /// Moves the clock, delivering the tick the app asked for if its deadline falls inside.
    pub fn advance(&mut self, ms: u64) {
        let end = self.now + ms;
        while let Some(deadline) = self.app.next_deadline().filter(|&deadline| deadline <= end) {
            self.now = deadline.max(self.now);
            self.event(Event::Tick);
        }
        self.now = end;
    }

    /// Draws a frame if the app wants one, as the runtime does.
    pub fn settle(&mut self) {
        if self.app.needs_draw() {
            self.draw();
            self.frames += 1;
        }
    }

    /// Draws a frame whether or not the app asked for one.
    /// What the frame lacked (a picture, a PDF's text) is asked of the files thread, as the
    /// runtime does after a frame, and the frame is drawn again with the answers.
    pub fn draw(&mut self) {
        for _ in 0..8 {
            let app = &mut self.app;
            self.terminal.draw(|frame| app.view(frame)).expect("a frame is drawn");
            let wanted = self.app.attach.take_wanted();
            if wanted.is_empty() {
                break;
            }
            self.carry_out(wanted.into_iter().map(Command::Files).collect());
        }
    }

    /// Where a colour is on screen, as ink or as ground: `(row, first column, cells)` for every
    /// row that has it. A picture in half-blocks is found by its colours, not its characters
    /// (a cell of one colour is drawn as a blank on that ground).
    pub fn coloured(&mut self, (r, g, b): (u8, u8, u8)) -> Vec<(u16, u16, usize)> {
        use ratatui::style::Color;
        self.draw();
        let buffer = self.terminal.backend().buffer();
        let colour = Color::Rgb(r, g, b);
        let area = buffer.area;
        (area.top()..area.bottom())
            .filter_map(|y| {
                let cells: Vec<u16> = (area.left()..area.right())
                    .filter(|x| {
                        let cell = &buffer[(*x, y)];
                        cell.bg == colour || (cell.fg == colour && cell.symbol().trim() != "")
                    })
                    .collect();
                cells.first().map(|first| (y, *first, cells.len()))
            })
            .collect()
    }

    /// The frame as cells, after a draw.
    #[allow(dead_code)]
    pub fn buffer(&mut self) -> ratatui::buffer::Buffer {
        self.draw();
        self.terminal.backend().buffer().clone()
    }

    /// The screen as text.
    pub fn screen(&mut self) -> String {
        self.draw();
        screen::text(self.terminal.backend().buffer())
    }

    /// The sync status as the page header shows it (the list's, the editor's): the label the
    /// app has, when the screen shows it whole; empty otherwise.
    pub fn pill(&mut self) -> String {
        if !self.app.sync.enabled {
            return String::new();
        }
        let label = self.app.sync.label(self.app.now);
        if self.screen().contains(&label) { label } else { String::new() }
    }

    /// The screen with every run of blanks and line breaks as one space, for sentences that wrap.
    pub fn flat(&mut self) -> String {
        self.screen().split_whitespace().collect::<Vec<_>>().join(" ")
    }

    /// The screen as text, then where the cursor is, then every styled run.
    pub fn snapshot(&mut self) -> String {
        let text = self.screen();
        let cursor = match self.cursor() {
            Some(Position { x, y }) => format!("cursor: column {x}, row {y}"),
            None => "cursor: hidden".to_owned(),
        };
        let styles = screen::styles(self.terminal.backend().buffer(), self.app.theme.base());
        format!("{text}--\n{cursor}\n--\n{styles}")
    }

    /// Where the frame left the cursor, when it shows one.
    pub fn cursor(&mut self) -> Option<Position> {
        self.draw();
        let shown = self.terminal.backend().cursor_visible();
        shown.then(|| self.terminal.backend().cursor_position())
    }

    /// Back to the list page, as `Esc` / `q` would from each page.
    pub fn back_to_list(&mut self) {
        use raven_tui::shell::Page;
        for _ in 0..8 {
            if *raven_tui::shell::top(&self.app) == Page::List {
                break;
            }
            self.run_command("page.back");
        }
        self.app.shell.popup = None;
        self.app.set_focus(raven_tui::screens::LIST);
    }

    /// Opens the note titled `title` from the list with the keyboard (going back to the list
    /// first, as a user would).
    pub fn open(&mut self, title: &str) {
        self.back_to_list();
        let row = (0..self.app.list_len())
            .find(|&row| self.app.listed(row).is_some_and(|note| note.title == title))
            .unwrap_or_else(|| panic!("{title:?} is not in the list: {:?}", self.titles()));
        self.key(KeyCode::Home);
        for _ in 0..row {
            self.key(KeyCode::Down);
        }
        self.key(KeyCode::Enter);
    }

    /// `M` on the list: the graph page (from any page: back to the list first).
    pub fn show_graph(&mut self) {
        self.back_to_list();
        self.chord(KeyCode::Char('M'), KeyModifiers::SHIFT);
    }

    /// The page stack, root first: `list`, `graph`, `hnote`, `viewer`, and the editor as its
    /// note's title.
    pub fn pages(&self) -> Vec<String> {
        use raven_tui::shell::Page;
        self.app
            .shell
            .stack
            .iter()
            .map(|page| match page {
                Page::Editor => {
                    self.app.note.as_ref().map_or("untitled".to_owned(), |open| open.title.clone())
                }
                Page::List => "list".to_owned(),
                other => other.name().to_owned(),
            })
            .collect()
    }

    /// `A` on the list: a new note, opened in the editor (from any page: back to the list first).
    pub fn new_note(&mut self) {
        self.back_to_list();
        self.chord(KeyCode::Char('A'), KeyModifiers::SHIFT);
    }

    /// A `:` command typed on the command row: the vim engine's `:` line on the editor page
    /// (from Normal mode: Insert or Visual mode is left first), the shell's elsewhere.
    pub fn ex(&mut self, line: &str) {
        if raven_tui::vim_editor::active(&self.app) {
            use raven_core::vim::ModeView;
            for _ in 0..3 {
                if matches!(raven_tui::vim_editor::mode(&self.app), ModeView::Normal) {
                    break;
                }
                self.key(KeyCode::Esc);
            }
            self.key(KeyCode::Char(':'));
            for c in line.chars() {
                self.key(KeyCode::Char(c));
            }
            self.key(KeyCode::Enter);
            return;
        }
        self.run_command("row.command");
        for c in line.chars() {
            self.key(KeyCode::Char(c));
        }
        self.key(KeyCode::Enter);
    }

    /// The open note's text as the editor has it.
    pub fn text(&self) -> String {
        self.app.note.as_ref().expect("a note is open").editor.text()
    }

    /// The titles in the list, top to bottom.
    pub fn titles(&self) -> Vec<String> {
        (0..self.app.list_len())
            .filter_map(|row| self.app.listed(row))
            .map(|note| note.title.clone())
            .collect()
    }

    /// The text of a note as the store has it.
    pub fn stored(&self, title: &str) -> Option<String> {
        let notes = self.store.list_notes().expect("the notes can be read");
        notes.into_iter().find(|note| note.title == title).map(|note| note.content)
    }

    pub fn alt(&mut self, c: char) {
        self.chord(KeyCode::Char(c), KeyModifiers::ALT);
    }

    /// The area the note's text is drawn in.
    pub fn text_area(&self) -> ratatui::layout::Rect {
        use raven_tui::screens::note;
        note::areas(self.app.layout().note, note::chrome(&self.app)).text
    }

    /// What each row of the editor shows, top to bottom (the desktop specs' `editorLines()`,
    /// by visual row).
    pub fn editor_rows(&mut self) -> Vec<String> {
        self.draw();
        let editor = &mut self.app.note.as_mut().expect("a note is open").editor;
        editor.view().rows.iter().map(|row| row.text()).collect()
    }

    /// The open note's selected text: the Visual area in Visual mode, else the editor's
    /// selection (reading view, a format chord's placeholder).
    pub fn selected(&self) -> Option<String> {
        if let Some(text) = raven_tui::vim_editor::visual_text(&self.app) {
            return Some(text);
        }
        self.app.note.as_ref().expect("a note is open").editor.selected_text()
    }

    /// The caret's offset in the open note.
    pub fn caret(&self) -> usize {
        self.app.note.as_ref().expect("a note is open").editor.selection().head
    }

    /// The cell where `needle` first appears on screen, as `(column, row)`.
    pub fn find(&mut self, needle: &str) -> Option<(u16, u16)> {
        self.draw();
        let buffer = self.terminal.backend().buffer();
        let area = buffer.area;
        for y in area.top()..area.bottom() {
            // The row's text with the column each byte of it is drawn at.
            let mut line = String::new();
            let mut columns = Vec::new();
            let mut skip = 0usize;
            for x in area.left()..area.right() {
                if skip > 0 {
                    skip -= 1;
                    continue;
                }
                let symbol = buffer[(x, y)].symbol();
                columns.extend(std::iter::repeat_n(x, symbol.len()));
                line.push_str(symbol);
                skip = ratatui::text::Span::raw(symbol).width().saturating_sub(1);
            }
            if let Some(byte) = line.find(needle) {
                return Some((columns[byte], y));
            }
        }
        None
    }

    /// The text drawn in `area`, one line per row, each cut to the area's columns.
    pub fn region(&mut self, area: ratatui::layout::Rect) -> String {
        let screen = self.screen();
        let rows = screen.lines().skip(usize::from(area.y)).take(usize::from(area.height));
        rows.map(|line| {
            line.chars().skip(usize::from(area.x)).take(usize::from(area.width)).collect::<String>()
        })
        .collect::<Vec<_>>()
        .join("\n")
    }

    /// [`Self::region`] with every run of blanks and line breaks as one space.
    pub fn region_flat(&mut self, area: ratatui::layout::Rect) -> String {
        self.region(area).split_whitespace().collect::<Vec<_>>().join(" ")
    }

    /// The list page's text, for sentences that wrap in it.
    pub fn explorer_text(&mut self) -> String {
        let area = self.app.layout().page;
        self.region_flat(area)
    }

    /// The cell where `needle` first appears inside `area` (narrow characters only).
    pub fn cell_in(&mut self, area: ratatui::layout::Rect, needle: &str) -> (u16, u16) {
        let region = self.region(area);
        for (row, line) in region.lines().enumerate() {
            if let Some(byte) = line.find(needle) {
                return (area.x + line[..byte].chars().count() as u16, area.y + row as u16);
            }
        }
        panic!("{needle:?} is not in {area:?}:\n{region}");
    }

    /// The cell where `needle` first appears in the note pane (its title, text and bars), not
    /// in the tab bar or the explorer.
    pub fn cell_in_note(&mut self, needle: &str) -> (u16, u16) {
        let area = self.app.layout().note;
        self.cell_in(area, needle)
    }

    /// As [`Self::find`], for something that must be there.
    pub fn cell_of(&mut self, needle: &str) -> (u16, u16) {
        match self.find(needle) {
            Some(cell) => cell,
            None => panic!("{needle:?} is not on screen:\n{}", self.screen()),
        }
    }

    /// How many times `needle` appears on screen.
    pub fn count(&mut self, needle: &str) -> usize {
        self.screen().matches(needle).count()
    }

    /// The style of a cell, as `fg on bg [modifiers]` would need: its colours and modifiers.
    pub fn style_at(&mut self, column: u16, row: u16) -> ratatui::style::Style {
        self.draw();
        self.terminal.backend().buffer()[(column, row)].style()
    }

    /// The screen as an HTML page, colours and attributes included — for evidence of a run
    /// that a person can look at (the snapshots hold the same information as text).
    pub fn html(&mut self) -> String {
        use ratatui::style::{Color, Modifier};
        use std::fmt::Write as _;
        self.draw();
        let buffer = self.terminal.backend().buffer();
        let css = |color: Option<Color>, fallback: &str| match color {
            Some(Color::Rgb(r, g, b)) => format!("#{r:02x}{g:02x}{b:02x}"),
            _ => fallback.to_owned(),
        };
        let cursor =
            self.terminal.backend().cursor_visible().then(|| self.terminal.backend().cursor_position());
        let mut out = String::from(
            "<!doctype html><meta charset=\"utf-8\"><body style=\"margin:0;background:#1e1e1e\">\
             <pre style=\"margin:12px;font:14px/1.25 Menlo,'SF Mono',monospace;color:#dadada\">",
        );
        let area = buffer.area;
        for y in area.top()..area.bottom() {
            let mut skip = 0usize;
            for x in area.left()..area.right() {
                if skip > 0 {
                    skip -= 1;
                    continue;
                }
                let cell = &buffer[(x, y)];
                let style = cell.style();
                let mut rules =
                    format!("color:{};background:{}", css(style.fg, "#dadada"), css(style.bg, "#1e1e1e"));
                for (flag, rule) in [
                    (Modifier::BOLD, "font-weight:bold"),
                    (Modifier::ITALIC, "font-style:italic"),
                    (Modifier::UNDERLINED, "text-decoration:underline"),
                    (Modifier::CROSSED_OUT, "text-decoration:line-through"),
                ] {
                    if style.add_modifier.contains(flag) {
                        let _ = write!(rules, ";{rule}");
                    }
                }
                if cursor.is_some_and(|at| (at.x, at.y) == (x, y)) {
                    rules.push_str(";outline:1px solid #dadada;outline-offset:-1px");
                }
                let symbol = cell.symbol();
                skip = ratatui::text::Span::raw(symbol).width().saturating_sub(1);
                let text = symbol.replace('&', "&amp;").replace('<', "&lt;");
                let _ = write!(out, "<span style=\"{rules}\">{text}</span>");
            }
            out.push('\n');
        }
        out.push_str("</pre>");
        out
    }

    /// Puts the list's keyboard on the row of the note titled `title`.
    pub fn select_row(&mut self, title: &str) {
        let row = (0..self.app.list_len())
            .find(|&row| self.app.listed(row).is_some_and(|note| note.title == title))
            .unwrap_or_else(|| panic!("{title:?} is not in the list: {:?}", self.titles()));
        self.back_to_list();
        self.key(KeyCode::Home);
        for _ in 0..row {
            self.key(KeyCode::Down);
        }
    }

    /// Reads the note list again, as after a sync changed it.
    pub fn reload(&mut self) {
        self.carry_out(vec![Command::Store(StoreRequest::Load)]);
    }

    /// Keys in vim's notation (`A world<Esc>`, `<C-r>`, `:q<CR>`), as a terminal sends them:
    /// a capital with the shift flag, `<C-x>` with Control.
    pub fn vim(&mut self, notation: &str) {
        use raven_core::vim::Key;
        for key in raven_core::vim::parse_keys(notation) {
            let (code, modifiers) = match key {
                Key::Char(c) if c.is_uppercase() => (KeyCode::Char(c), KeyModifiers::SHIFT),
                Key::Char(c) => (KeyCode::Char(c), KeyModifiers::NONE),
                Key::Ctrl(c) => (KeyCode::Char(c), KeyModifiers::CONTROL),
                Key::Esc => (KeyCode::Esc, KeyModifiers::NONE),
                Key::Enter => (KeyCode::Enter, KeyModifiers::NONE),
                Key::Backspace => (KeyCode::Backspace, KeyModifiers::NONE),
                Key::Delete => (KeyCode::Delete, KeyModifiers::NONE),
                Key::Tab => (KeyCode::Tab, KeyModifiers::NONE),
                Key::ShiftTab => (KeyCode::BackTab, KeyModifiers::SHIFT),
                Key::Up => (KeyCode::Up, KeyModifiers::NONE),
                Key::Down => (KeyCode::Down, KeyModifiers::NONE),
                Key::Left => (KeyCode::Left, KeyModifiers::NONE),
                Key::Right => (KeyCode::Right, KeyModifiers::NONE),
                Key::Home => (KeyCode::Home, KeyModifiers::NONE),
                Key::End => (KeyCode::End, KeyModifiers::NONE),
                Key::PageUp => (KeyCode::PageUp, KeyModifiers::NONE),
                Key::PageDown => (KeyCode::PageDown, KeyModifiers::NONE),
                // `<C-Left>` / `<C-Right>`: Option+← / → as kitty and WezTerm send them.
                Key::WordLeft => (KeyCode::Left, KeyModifiers::ALT),
                Key::WordRight => (KeyCode::Right, KeyModifiers::ALT),
            };
            self.chord(code, modifiers);
        }
    }

    /// Insert mode at the end of the note (`GA`, from Normal mode), for flows that type after
    /// what a note holds.
    pub fn append(&mut self) {
        for _ in 0..3 {
            if self.mode() == "NORMAL" {
                break;
            }
            self.key(KeyCode::Esc);
        }
        self.vim("GA");
    }

    /// The editor's mode as the status row names it (`NORMAL`, `INSERT`, `VISUAL`, …).
    pub fn mode(&self) -> String {
        raven_tui::vim_editor::label(raven_tui::vim_editor::mode(&self.app)).to_owned()
    }

    /// The line the vim cursor is on, 0-based.
    pub fn cursor_line(&self) -> usize {
        let open = self.app.note.as_ref().expect("a note is open");
        let at = self.app.vim.engine.cursor_offset(&open.editor);
        open.editor.rope().char_to_line(at)
    }

    /// The data dir (`~/.raven` of this run).
    pub fn data_path(&self) -> std::path::PathBuf {
        self.data.path().to_path_buf()
    }

    /// Sets a note's timestamps in the store (the desktop specs' `UPDATE notes SET updated_at`)
    /// and reads the list again.
    pub fn set_times(&mut self, title: &str, created: Option<&str>, updated: Option<&str>) {
        for (column, value) in [("created_at", created), ("updated_at", updated)] {
            if let Some(value) = value {
                self.store
                    .connection()
                    .execute(&format!("UPDATE notes SET {column} = ?1 WHERE title = ?2"), [value, title])
                    .expect("the note is updated");
            }
        }
        self.reload();
    }

    /// A stored note's `(is_pinned, is_deleted)`, or `None` when the row is gone.
    pub fn row_flags(&self, title: &str) -> Option<(bool, bool)> {
        self.store
            .connection()
            .query_row("SELECT is_pinned, is_deleted FROM notes WHERE title = ?1", [title], |row| {
                Ok((row.get::<_, i64>(0)? != 0, row.get::<_, i64>(1)? != 0))
            })
            .ok()
    }

    pub fn saves(&self) -> Vec<&str> {
        self.sent
            .iter()
            .filter_map(|request| match request {
                StoreRequest::Save { content, .. } => Some(&**content),
                _ => None,
            })
            .collect()
    }
}
