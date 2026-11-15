//! Phase 3's acceptance, on the real binary against the fake API: `sync-conflict.spec.ts`
//! (typing while an upload is in flight), a rejected token fixed through `:settings` (F2 and an
//! `$EDITOR` script) with the pill following, a dev run kept to `~/.raven/dev/`, and the proof that a run reaches this machine only — the process's sockets are
//! read from the OS, not from the app.

use std::time::{Duration, Instant};

use raven_store::Store;
use raven_store::sync_state::REVISION_CURSOR;
use raven_testkit::pty::Session;
use raven_testkit::{FakeApi, TempData};
use serde_json::json;

use crate::{keys, start, start_with};

const TOKEN: &str = "pty-terminal-token";

/// The internet sockets a process holds, by name (`lsof -i`'s NAME column).
pub(crate) fn internet_sockets(pid: u32) -> Vec<String> {
    // `lsof -i` exits 1 and prints nothing when the process has no internet sockets.
    let output = std::process::Command::new("lsof")
        .args(["-a", "-n", "-P", "-i", "-p", &pid.to_string(), "-F", "n"])
        .output()
        .expect("lsof is needed to prove where the app connects");
    String::from_utf8_lossy(&output.stdout)
        .lines()
        .filter_map(|line| line.strip_prefix('n'))
        .map(str::to_owned)
        .collect()
}

/// Every end of a socket's name (`127.0.0.1:50000->127.0.0.1:8080`) is on this machine.
pub(crate) fn is_loopback_socket(name: &str) -> bool {
    name.split("->").all(|end| end.starts_with("127.0.0.1:") || end.starts_with("[::1]:"))
}

pub(crate) fn until(what: &str, ready: impl Fn() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(20);
    while !ready() {
        assert!(Instant::now() < deadline, "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(20));
    }
}

/// The ribbon and the explorer pane of a 100-column terminal end here (`App::layout`: 3 + 24
/// columns); the pill is in them. The settings screen's list is as wide as the two together.
const EXPLORER_CELLS: usize = 27;

/// The sync pill's words: the last rows of the explorer pane, from its mark on, unwrapped.
pub(crate) fn pill(screen: &str) -> String {
    let rows: Vec<String> = screen.lines().map(|line| line.chars().take(EXPLORER_CELLS).collect()).collect();
    let Some(at) = rows.iter().rposition(|row| row.contains(['●', '!', '↻'])) else {
        return String::new();
    };
    let words: Vec<&str> = rows[at..].iter().flat_map(|row| row.split_whitespace()).skip(1).collect();
    words.join(" ")
}

pub(crate) fn wait_for_pill(session: &Session, starts_with: &str) -> String {
    session.wait_for(&format!("the pill to read {starts_with:?}"), |screen| {
        pill(screen).starts_with(starts_with)
    })
}

fn local_content(data: &TempData, id: &str) -> String {
    let store = Store::open(&data.db_path()).expect("the database opens");
    store.get_note(id).expect("the note is read").map(|note| note.content).unwrap_or_default()
}

pub(crate) fn quit(mut session: Session) {
    session.send(keys::CTRL_Q);
    assert_eq!(session.wait_exit(), 0);
}

#[test]
fn typing_while_an_upload_is_in_flight_does_not_create_a_conflict_copy() {
    let api = FakeApi::start();
    let created = "2026-09-14T09:00:00.000Z";
    // Created on another device: this one only ever sees it through a pull.
    api.seed(json!({
        "id": "nyc-note", "title": "places in nyc to visit", "content": "Original list",
        "isPinned": false, "isDeleted": false, "createdAt": created, "updatedAt": created,
    }));
    let data = TempData::new();
    let mut session = start_with(&data, 100, 30, &[("RAVEN_TEST_API_URL", &api.url())]);
    // The list cuts the title at this width; the store has it whole (below).
    session.wait_for_text("places in nyc");
    session.send(keys::ENTER);
    session.wait_for_text("Original list");

    // First burst: saved locally, then pushed after the debounce. Hold that push open.
    api.hold();
    session.send(keys::CTRL_END);
    session.send(" first");
    api.wait_for("the first push", |api| api.pushes().len() == 1);
    assert!(api.pushes()[0][0]["content"].as_str().unwrap_or_default().contains("first"));
    // The request is open right now, so the process holds a socket — and the OS says both of
    // its ends are on this machine.
    let sockets = internet_sockets(session.pid());
    assert!(!sockets.is_empty(), "the upload in flight is a socket lsof can see");
    assert!(sockets.iter().all(|name| is_loopback_socket(name)), "{sockets:?}");
    assert!(sockets.iter().any(|name| name.ends_with(&format!("->127.0.0.1:{}", api.port()))), "{sockets:?}");

    // Second burst lands while the first upload is still in flight.
    session.send(" second");
    until("the second burst to be saved", || local_content(&data, "nyc-note").contains("first second"));
    api.release();
    api.wait_for("the first push to be applied", |api| {
        api.note("nyc-note").is_some_and(|note| note.content().contains("first"))
    });

    // A later keystroke pushes the mid-flight edit; its base must be the revision the server
    // acknowledged, or the server keeps a copy of "its" text.
    session.send(" third");
    api.wait_for("the last text on the server", |api| {
        api.note("nyc-note").is_some_and(|note| note.content().contains("first second third"))
    });
    assert!(api.pushes().len() >= 2);
    let titles: Vec<String> = api.notes().iter().map(|note| note.title().to_owned()).collect();
    assert_eq!(titles, ["places in nyc to visit"]);

    // The app pulls after every push: local state matches the server, with no copy either.
    until("the cursor to catch up", || {
        let store = Store::open(&data.db_path()).expect("the database opens");
        store.sync_state(REVISION_CURSOR).expect("the cursor is read") == Some(api.revision().to_string())
    });
    until("nothing left to push", || {
        let store = Store::open(&data.db_path()).expect("the database opens");
        raven_net::count_pending(&store).expect("the queue is read") == 0
    });
    let store = Store::open(&data.db_path()).expect("the database opens");
    let local: Vec<String> = store.list_notes().expect("notes").into_iter().map(|note| note.title).collect();
    assert_eq!(local, ["places in nyc to visit"]);
    let screen = session.screen();
    assert!(!screen.contains("conflict copy"), "{screen}");
    assert!(screen.contains("first second third"), "{screen}");
    drop(store);
    quit(session);
}

/// An `$EDITOR` for `:settings` (F2): a script that sets `key` to `value` in the file it is
/// given, writing it in place (as an editor saving keeps the file's mode).
#[cfg(unix)]
pub(crate) fn editor_script(data: &TempData, name: &str, key: &str, value: &str) -> String {
    use std::os::unix::fs::PermissionsExt as _;
    let path = data.path().join(format!("{name}.sh"));
    let script = format!(
        "#!/bin/sh\nawk '{{ if ($0 ~ /^{key} = /) print \"{key} = \\\"{value}\\\"\"; else print }}' \"$1\" > \"$1.new\" && cat \"$1.new\" > \"$1\" && rm \"$1.new\"\n"
    );
    std::fs::write(&path, script).expect("the editor script is written");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).expect("chmod");
    path.to_string_lossy().into_owned()
}

/// The plan's real-pty check for `:settings`: `EDITOR=<script>` is run on settings.toml (F2
/// until V3's command row), the app takes the terminal back, reloads, and the next sync
/// carries the token the script wrote.
#[cfg(unix)]
#[test]
fn a_rejected_token_is_fixed_through_settings_and_the_pill_follows() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let data = TempData::new();
    let editor = editor_script(&data, "editor", "api_token", TOKEN);
    let stats = data.path().join("stats.json");
    let mut session = start_with(
        &data,
        100,
        30,
        &[
            ("RAVEN_TEST_API_URL", &api.url()),
            ("EDITOR", &editor),
            ("VISUAL", ""),
            ("RAVEN_TUI_STATS_FILE", &stats.to_string_lossy()),
        ],
    );
    wait_for_pill(&session, "api token rejected · check settings");

    // F2: the editor runs on settings.toml (the app gives it the terminal, then takes it back).
    session.send(keys::F2);
    // Saving it is enough: no restart, the next run carries it.
    wait_for_pill(&session, "synced");
    assert!(session.modes().alternate_screen, "the app has the terminal back");

    // It is in settings.toml, owner-only, and in no other file of the data dir.
    let path = data.path().join("settings.toml");
    let toml = std::fs::read_to_string(&path).expect("settings.toml");
    assert!(toml.contains(&format!("api_token = \"{TOKEN}\"")), "{toml}");
    assert!(toml.contains("# refine (Shift+R)"), "the rest of the file is as it was");
    assert_eq!(raven_store::fsx::mode(&path), Some(0o600));
    let mut files: Vec<String> = std::fs::read_dir(data.path())
        .expect("the data dir can be listed")
        .map(|entry| entry.expect("an entry").file_name().to_string_lossy().into_owned())
        .filter(|name| !name.ends_with("-wal") && !name.ends_with("-shm") && !name.ends_with(".sh"))
        .filter(|name| name != "stats.json")
        .collect();
    files.sort();
    assert_eq!(files, ["blobs", "lock", "raven.db", "settings.toml"]);

    // A note written now reaches the server, with the token on the request.
    session.send("+");
    session.wait_for_text("new note (1)");
    session.send("from the terminal");
    api.wait_for("the note on the server", |api| {
        api.notes().iter().any(|note| note.content() == "from the terminal")
    });
    let bearer = Some(format!("Bearer {TOKEN}"));
    let pushes: Vec<_> = api.api_calls().into_iter().filter(|call| call.path() == "/api/sync/push").collect();
    assert!(!pushes.is_empty() && pushes.iter().all(|call| call.authorization == bearer));

    // Whatever sockets the process holds, both ends are on this machine.
    let sockets = internet_sockets(session.pid());
    assert!(sockets.iter().all(|name| is_loopback_socket(name)), "{sockets:?}");

    // The token never went to the terminal.
    let written = String::from_utf8_lossy(&session.raw()).into_owned();
    assert!(!written.contains(TOKEN), "the token was written to the terminal");
    quit(session);
    // The plan's budget for the reload after `:settings` (read, parse, apply): ≤ 20 ms.
    let stats: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&stats).expect("stats")).expect("json");
    let reload = stats["reloadMs"].as_f64().expect("a reload was timed");
    println!("settings.toml reload after :settings: {reload:.3} ms");
    assert!(reload <= 20.0, "{reload} ms");
}

#[test]
fn an_unreachable_server_keeps_the_note_here_and_sync_now_uploads_it_later() {
    let api = FakeApi::start();
    api.set_down(true);
    let data = TempData::new();
    let mut session = start_with(&data, 100, 30, &[("RAVEN_TEST_API_URL", &api.url())]);
    wait_for_pill(&session, "saved locally · retry sync");
    session.send("+");
    session.wait_for_text("new note (1)");
    session.send("written offline");
    until("the note to be saved", || {
        let store = Store::open(&data.db_path()).expect("the database opens");
        store.list_notes().expect("notes").iter().any(|note| note.content == "written offline")
    });
    assert_eq!(api.notes().len(), 0);

    api.set_down(false);
    session.send(keys::F5);
    api.wait_for("the note on the server", |api| {
        api.notes().iter().any(|note| note.content() == "written offline")
    });
    wait_for_pill(&session, "synced");
    quit(session);
}

#[test]
fn without_a_pinned_server_a_guarded_run_sends_nothing_at_all() {
    // No RAVEN_TEST_API_URL: the address resolves as it would for a person (here to the
    // production one), and the guard every test run carries refuses it before a socket opens.
    let data = TempData::new();
    let mut session = start(&data, 100, 30);
    wait_for_pill(&session, "saved locally · retry sync");
    session.send(keys::F5);
    session.wait_for_text("no file is open");
    wait_for_pill(&session, "saved locally · retry sync");
    assert_eq!(internet_sockets(session.pid()), [] as [&str; 0], "the app holds no internet socket");
    quit(session);
}

/// `make tui` sets `IS_DEV=true`. A server and a token in `~/.raven/settings.toml` are the
/// owner's real ones: a dev run uses `~/.raven/dev/` and must not use them, nor leave its own for
/// the next normal run. (Here both servers are fakes on this machine.)
#[cfg(unix)]
#[test]
fn a_dev_run_uses_none_of_what_a_normal_run_saved_and_saves_nothing_a_normal_run_reads() {
    let real = FakeApi::start();
    real.require_token(Some(TOKEN));
    let dev = FakeApi::start();
    let data = TempData::new();
    let normal_settings = data.path().join("settings.toml");
    raven_store::settings::set(&normal_settings, "server_url", &real.url()).expect("the normal run's server");
    raven_store::settings::set(&normal_settings, "api_token", TOKEN).expect("the normal run's token");
    std::fs::create_dir_all(data.path().join("dev")).expect("dev/");
    raven_store::settings::set(&data.path().join("dev/settings.toml"), "server_url", &dev.url())
        .expect("the dev run's server");

    let other = FakeApi::start();
    let editor = editor_script(&data, "editor", "server_url", &other.url());
    let mut session = start_with(&data, 100, 30, &[("IS_DEV", "true"), ("EDITOR", &editor)]);
    wait_for_pill(&session, "synced");
    session.send("+");
    session.wait_for_text("new note (1)");
    session.send("a dev note");
    dev.wait_for("the dev note on the dev server", |api| {
        api.notes().iter().any(|note| note.content() == "a dev note")
    });
    // The normal run's server heard nothing, and its token went nowhere.
    assert_eq!(real.calls().len(), 0, "{:?}", real.calls());
    assert!(dev.calls().iter().all(|call| call.authorization.is_none()), "{:?}", dev.calls());

    // `:settings` in a dev run edits the dev run's file, and sync follows it at once.
    session.send(keys::F2);
    other.wait_for("a sync with the server the dev settings now name", |api| {
        api.api_calls().iter().any(|call| call.path() == "/api/sync/pull")
    });
    quit(session);
    let server = |path: &str| {
        let text = std::fs::read_to_string(data.path().join(path)).expect("settings.toml");
        raven_store::settings::parse(&text).expect("parses").settings.server_url
    };
    assert_eq!(server("dev/settings.toml"), other.url());
    assert_eq!(server("settings.toml"), real.url());
    assert_eq!(real.calls().len(), 0, "{:?}", real.calls());

    // The normal run that follows: its own server, with its token, and none of the dev notes.
    let session = start_with(&data, 100, 30, &[]);
    wait_for_pill(&session, "synced");
    let screen = session.wait_for_text("no notes yet");
    assert!(!screen.contains("new note (1)"), "{screen}");
    let calls = real.api_calls();
    let bearer = Some(format!("Bearer {TOKEN}"));
    assert!(!calls.is_empty() && calls.iter().all(|call| call.authorization == bearer), "{calls:?}");
    assert_eq!(real.notes().len(), 0, "no dev note reached it");
    let sockets = internet_sockets(session.pid());
    assert!(sockets.iter().all(|name| is_loopback_socket(name)), "{sockets:?}");
    quit(session);
    let list = |dir: &std::path::Path| {
        let mut files: Vec<String> = std::fs::read_dir(dir)
            .expect("the data dir can be listed")
            .map(|entry| entry.expect("an entry").file_name().to_string_lossy().into_owned())
            .filter(|name| !name.ends_with("-wal") && !name.ends_with("-shm") && !name.ends_with(".sh"))
            .collect();
        files.sort();
        files
    };
    assert_eq!(list(data.path()), ["blobs", "dev", "lock", "raven.db", "settings.toml"]);
    assert_eq!(list(&data.path().join("dev")), ["blobs", "lock", "raven.db", "settings.toml", "state.json"]);
}
