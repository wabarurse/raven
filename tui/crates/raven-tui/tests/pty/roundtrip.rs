//! `npm run test:tui:sync`, on the real binary: a note typed in the terminal app reaches the
//! real Go API (the throwaway `docker-compose.dev.yml` stack on loopback, started and torn
//! down by `tui/scripts/sync-roundtrip.mjs`), then a second device running the TypeScript
//! engine the desktop app runs, and that device's edit comes back onto this screen.
//!
//! Ignored by `cargo test`: there is no server unless the runner started one.

use std::time::{Duration, Instant};

use raven_testkit::TempData;
use raven_testkit::dev_stack::{DevStack, by_id};
use serde_json::{Value, json};

use crate::Keys as _;
use crate::{keys, start_with};

/// The internet sockets a process holds, by name (`lsof -i`'s NAME column).
fn internet_sockets(pid: u32) -> Vec<String> {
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

fn is_loopback_socket(name: &str) -> bool {
    name.split("->").all(|end| end.starts_with("127.0.0.1:") || end.starts_with("[::1]:"))
}

/// The 0-based cell where `needle` starts on screen.
fn cell_of(screen: &str, needle: &str) -> (u16, u16) {
    for (row, line) in screen.lines().enumerate() {
        if let Some(at) = line.find(needle) {
            return (line[..at].chars().count() as u16, row as u16);
        }
    }
    panic!("{needle:?} is not on screen:\n{screen}");
}

/// Syncs the second device until `found` picks something out of what it holds.
fn second_device_sees<T>(what: &str, sync: impl Fn() -> Value, found: impl Fn(&Value) -> Option<T>) -> T {
    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        let state = sync();
        if let Some(value) = found(&state) {
            return value;
        }
        assert!(Instant::now() < deadline, "the second device never saw {what}: {state}");
        std::thread::sleep(Duration::from_millis(200));
    }
}

#[cfg(unix)]
#[test]
#[ignore = "needs the dev stack: npm run test:tui:sync"]
fn a_note_typed_in_the_terminal_reaches_the_server_and_a_second_device_and_comes_back() {
    let stack = DevStack::from_env();
    let second = stack.second_device();
    let data = TempData::new();
    // The server is pinned and nothing else is given: the token is entered like a person would.
    let mut session = start_with(&data, 100, 30, &[("RAVEN_TEST_API_URL", stack.url())]);

    // The real server's 401, in the app's words.
    session.wait_for("the pill to say the token was rejected", |screen| {
        screen.contains("api token") && screen.contains("rejected")
    });
    session.send(keys::F2);
    let screen = session.wait_for_text("raven server");
    assert!(screen.contains(&format!("now using {}", stack.url())), "{screen}");
    let (column, row) = cell_of(&screen, "no token ");
    session.send(&keys::click(column, row));
    session.send(stack.token());
    session.wait_for_text(&"•".repeat(stack.token().chars().count()));
    session.send(keys::ENTER);
    session.wait_for_text("a token is stored on this device");
    let (column, row) = cell_of(&session.screen(), "test connection");
    session.send(&keys::click(column, row));
    session.wait_for_text("the server accepted the api token");
    session.send(keys::ESC);
    session.wait_for("the pill to say synced", |screen| screen.contains("synced"));

    // Typed here …
    let marker = format!("typed in the terminal {}", std::process::id());
    session.send(keys::NEW);
    session.wait_for("a new note to open", |screen| screen.contains("new note ("));
    session.send(&marker);
    session.wait_for_text(&marker);

    // … it is on the server and on a second device, which never talked to this one.
    let id = second_device_sees(
        "the terminal's note",
        || second.sync(),
        |state| {
            state["notes"]
                .as_array()?
                .iter()
                .find(|note| note["content"] == json!(marker))
                .and_then(|note| note["id"].as_str().map(str::to_owned))
        },
    );

    // While the app is connected, the OS says where: this machine, the API's port.
    let sockets = internet_sockets(session.pid());
    assert!(sockets.iter().all(|name| is_loopback_socket(name)), "{sockets:?}");

    // The second device rewrites it, and after a sync the open note shows that text.
    let back = format!("{marker} — and back from the second device");
    let state = second.run(json!([{ "op": "update", "id": id, "content": back }, { "op": "sync" }]));
    assert_eq!(state["pending"], json!(0));
    session.editor_ex("sync");
    session.wait_for_text("and back from the second device");

    // Both ends agree, nothing is queued, and the text exists once on each: no copy was made.
    // (The server is shared with the engine tests, so other notes — their conflict copies
    // among them — are on both devices too; this note is told apart by what was typed.)
    let store = raven_store::Store::open(&data.db_path()).expect("the database opens");
    assert_eq!(store.get_note(&id).expect("reads").expect("the note is here").content, back);
    assert_eq!(raven_net::count_pending(&store).expect("the queue is read"), 0);
    let mine: Vec<String> = store
        .list_notes()
        .expect("lists")
        .into_iter()
        .filter(|note| note.content.contains(&marker))
        .map(|note| note.id)
        .collect();
    assert_eq!(mine, std::slice::from_ref(&id));
    drop(store);
    let state = second.sync();
    assert_eq!(by_id(&state["notes"], &id).expect("still there")["content"], json!(back));
    let theirs = state["notes"]
        .as_array()
        .expect("notes")
        .iter()
        .filter(|note| note["content"].as_str().is_some_and(|content| content.contains(&marker)));
    assert_eq!(theirs.count(), 1);

    // The token went to the terminal as bullets only.
    let written = String::from_utf8_lossy(&session.raw()).into_owned();
    assert!(!written.contains(stack.token()), "the token was written to the terminal");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}
