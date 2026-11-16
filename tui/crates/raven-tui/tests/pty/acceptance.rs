//! Phase 1's acceptance, on the real binary: launch on an empty dir, create a note, type, quit,
//! relaunch, the text is there; the database is the one the TypeScript clients build; nothing
//! opened a socket.

use raven_store::{Store, schema};
use raven_testkit::TempData;

use crate::Keys as _;
use crate::{keys, relaunch_and_read, start, start_and_write};

/// The internet sockets a process holds, one per line; empty when it has none.
fn sockets_of(pid: u32) -> String {
    #[cfg(target_os = "linux")]
    {
        let fds = std::fs::read_dir(format!("/proc/{pid}/fd")).expect("the process's fds can be listed");
        fds.filter_map(|entry| std::fs::read_link(entry.ok()?.path()).ok())
            .map(|target| target.display().to_string())
            .filter(|target| target.starts_with("socket:"))
            .collect::<Vec<_>>()
            .join("\n")
    }
    #[cfg(not(target_os = "linux"))]
    {
        // `lsof -i` exits 1 and prints nothing when the process has no internet sockets.
        let output = std::process::Command::new("lsof")
            .args(["-a", "-n", "-P", "-i", "-p", &pid.to_string()])
            .output()
            .expect("lsof is needed to prove the app opens no socket");
        String::from_utf8_lossy(&output.stdout).trim().to_owned()
    }
}

#[test]
fn create_type_quit_relaunch_and_the_text_is_there() {
    let data = TempData::new();
    let mut session = start_and_write(&data, "written in a real terminal", &[]);
    let screen = session.screen();
    assert!(screen.contains("live preview  5 words"), "{screen}");
    assert_eq!(sockets_of(session.pid()), "", "the app holds no internet socket");

    // Quit straight away, before the autosave pause has passed: quitting saves.
    session.quit();
    assert_eq!(session.wait_exit(), 0);

    let screen = relaunch_and_read(&data, "written in a real terminal");
    assert!(screen.contains("new note (1)"), "{screen}");

    // The file the binary wrote has the schema the TypeScript migrations build.
    let store = Store::open(&data.db_path()).expect("the database opens");
    let golden: serde_json::Value =
        serde_json::from_str(include_str!("../../../../golden/expected/schema.json")).expect("golden parses");
    let ours = schema::describe(store.connection());
    assert_eq!(ours["userVersion"], serde_json::json!(schema::SCHEMA_VERSION));
    for part in ["userVersion", "tables", "indexes"] {
        assert_eq!(ours[part], golden[part], "{part}");
    }
    let notes = store.list_notes().expect("the notes can be read");
    assert_eq!(notes.len(), 1);
    assert_eq!(
        (notes[0].title.as_str(), notes[0].content.as_str()),
        ("new note (1)", "written in a real terminal")
    );

    // Only the app's own files are in the data dir.
    let mut files: Vec<String> = std::fs::read_dir(data.path())
        .expect("the data dir can be listed")
        .map(|entry| entry.expect("an entry").file_name().to_string_lossy().into_owned())
        .filter(|name| !name.ends_with("-wal") && !name.ends_with("-shm"))
        .collect();
    files.sort();
    // `state.json` holds the open tabs and where the note was left (phase 5); `settings.toml` is
    // what the owner edits (v2 V1); `locks` holds the open note's and the sync leader's locks; `undo`
    // holds the note's undo file (v2 V5); `logs` takes stderr while the app runs.
    assert_eq!(files, ["blobs", "locks", "logs", "raven.db", "settings.toml", "state.json", "undo"]);
}

#[test]
fn autosave_writes_while_the_app_is_still_running() {
    let data = TempData::new();
    let mut session = start_and_write(&data, "saved after a pause", &[]);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    loop {
        // A second connection, as another process would open it.
        let store = Store::open(&data.db_path()).expect("the database opens");
        let notes = store.list_notes().expect("the notes can be read");
        if notes.first().is_some_and(|note| note.content == "saved after a pause") {
            break;
        }
        assert!(std::time::Instant::now() < deadline, "the text was not saved: {notes:?}");
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}

#[test]
fn mouse_reports_and_bracketed_paste_reach_the_app() {
    let data = TempData::new();
    {
        let mut store = Store::open(&data.db_path()).expect("the database opens");
        for (title, text) in [("alpha", "first note"), ("beta", "second note")] {
            let write = raven_store::NoteWrite {
                title: Some(title.to_owned()),
                ..raven_store::NoteWrite::content(text)
            };
            store.create_note(&write).expect("a note is created");
        }
    }
    let mut session = start(&data, 100, 30);
    let screen = session.wait_for_text("alpha");
    let row = screen.lines().position(|line| line.contains("alpha")).expect("alpha is listed") as u16;
    // A click selects the row, a second click on it opens it.
    session.send(&keys::click(4, row));
    session.send(&keys::click(4, row));
    session.wait_for_text("first note");

    session.send(keys::CTRL_END);
    session.send(&keys::paste(" and a pasted line\nwith [brackets]"));
    let screen = session.wait_for_text("with [brackets]");
    assert!(screen.contains("first note and a pasted line"), "{screen}");
    assert!(!screen.contains("[brackets]]"), "pasted text is not auto-paired: {screen}");

    session.quit();
    assert_eq!(session.wait_exit(), 0);
    let store = Store::open(&data.db_path()).expect("the database opens");
    let notes = store.list_notes().expect("the notes can be read");
    let alpha = notes.iter().find(|note| note.title == "alpha").expect("alpha exists");
    assert_eq!(alpha.content, "first note and a pasted line\nwith [brackets]");
}
