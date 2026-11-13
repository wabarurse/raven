//! What a person does to connect this device, on the real binary: the server's address and
//! then its token are entered in settings, the sync pill follows every step, and notes move
//! both ways. The run is not pinned to a server — it starts on the address a person's run
//! would use, with the guard every test carries refusing it — so the address typed in settings
//! is what points it at the fake API.
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, every screen the test looks at is also written there
//! (plus `transcript.txt` with all of them and the raw output of the session), as evidence.

use std::fmt::Write as _;
use std::path::PathBuf;

use raven_testkit::pty::Session;
use raven_testkit::{FakeApi, TempData};
use serde_json::json;

use crate::sync::{cell_of, internet_sockets, is_loopback_socket, pill, quit, wait_for_pill};
use crate::{keys, start};

const TOKEN: &str = "pty-connect-token";

struct Evidence {
    dir: Option<PathBuf>,
    step: usize,
    transcript: String,
}

impl Evidence {
    fn new() -> Self {
        let dir = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(PathBuf::from);
        if let Some(dir) = &dir {
            std::fs::create_dir_all(dir).expect("the evidence dir can be made");
        }
        Self { dir, step: 0, transcript: String::new() }
    }

    /// Keeps a screen the test has just asserted on.
    fn keep(&mut self, name: &str, what: &str, screen: &str) {
        self.step += 1;
        let entry = format!("[{:02}] {what}\n{}\n{screen}\n", self.step, "=".repeat(100));
        if let Some(dir) = &self.dir {
            std::fs::write(dir.join(format!("{:02}-{name}.txt", self.step)), &entry)
                .expect("evidence is written");
        }
        let _ = writeln!(self.transcript, "{entry}");
    }

    fn finish(&self, session: &Session, facts: &str) {
        if let Some(dir) = &self.dir {
            std::fs::write(dir.join("transcript.txt"), format!("{}{facts}\n", self.transcript))
                .expect("the transcript is written");
            std::fs::write(dir.join("session.ansi"), session.raw()).expect("the raw output is written");
        }
    }
}

#[test]
fn a_server_and_a_token_set_in_settings_connect_the_device() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let created = "2026-09-14T09:00:00.000Z";
    api.seed(json!({
        "id": "other-device-note", "title": "from the other device", "content": "written elsewhere",
        "isPinned": false, "isDeleted": false, "createdAt": created, "updatedAt": created,
    }));
    let data = TempData::new();
    let mut evidence = Evidence::new();
    let mut session = start(&data, 100, 30);

    // 1. Nothing is set: the address is the build's, the guard refuses it, nothing is sent.
    let screen = wait_for_pill(&session, "saved locally · retry sync");
    assert!(screen.contains("no notes yet"), "{screen}");
    assert_eq!(internet_sockets(session.pid()), [] as [&str; 0], "the app holds no internet socket");
    assert_eq!(api.calls().len(), 0);
    evidence.keep("launch", "launch with no server and no token set: the pill, bottom left", &screen);

    // 2. Settings names the address in use.
    session.send(keys::F2);
    let screen = session.wait_for_text("raven server");
    assert!(screen.contains(&format!("now using {}", raven_net::PROD_API_URL)), "{screen}");
    assert!(screen.contains("no token stored on this device"), "{screen}");
    evidence.keep("settings", "F2: settings, before anything is entered", &screen);

    // 3. The server's address is entered (the field opens with its text selected) and saved.
    //    That server wants a token this device does not have: the pill says so.
    session.send(&keys::paste(&api.url()));
    session.wait_for_text(&format!(" {} ", api.url()));
    session.send(keys::ENTER);
    let screen = session.wait_for_text(&format!("now using {}", api.url()));
    let flat = screen.split_whitespace().collect::<Vec<_>>().join(" ");
    assert!(flat.contains(&format!("server saved — notes now sync with {}.", api.url())), "{screen}");
    let screen = wait_for_pill(&session, "api token rejected · check settings");
    assert_eq!(pill(&screen), "api token rejected · check settings");
    evidence.keep(
        "server-saved",
        "the server's address pasted and saved; it rejects a run without a token (401)",
        &screen,
    );

    // 4. "test connection" names what is missing.
    let (column, row) = cell_of(&screen, "test connection");
    session.send(&keys::click(column, row));
    let screen = session.wait_for_text("this server requires an api token.");
    evidence.keep("test-connection", "\"test connection\" clicked, still without a token", &screen);

    // 5. The token is typed and shows as bullets.
    let (column, row) = cell_of(&screen, "no token ");
    session.send(&keys::click(column, row));
    session.send(TOKEN);
    let screen = session.wait_for_text(&"•".repeat(TOKEN.chars().count()));
    assert!(!screen.contains(TOKEN), "{screen}");
    evidence.keep("token-typed", "the token typed into its field: bullets, never the characters", &screen);

    // 6. Saved: the next run carries it and the pill turns to "synced".
    session.send(keys::ENTER);
    session.wait_for_text("a token is stored on this device");
    let screen = wait_for_pill(&session, "synced");
    assert!(screen.contains("api token saved"), "{screen}");
    assert!(!screen.contains(TOKEN), "{screen}");
    evidence.keep("token-saved", "enter: the token is saved and the sync that follows succeeds", &screen);

    // 7. Back in the explorer, the note made on the other device is here.
    session.send(keys::ESC);
    let screen = session.wait_for_text("from the other device");
    evidence.keep("pulled", "esc: the note from the other device has arrived", &screen);
    session.send(keys::ENTER);
    let screen = session.wait_for_text("written elsewhere");
    evidence.keep("pulled-open", "enter: that note, open", &screen);

    // 8. A note written here reaches the server with the token on the request.
    session.send(keys::CTRL_N);
    session.wait_for_text("new note (1)");
    session.send("written in the terminal");
    api.wait_for("the note on the server", |api| {
        api.notes().iter().any(|note| note.content() == "written in the terminal")
    });
    let screen = wait_for_pill(&session, "synced");
    assert!(screen.contains("written in the terminal"), "{screen}");
    evidence.keep(
        "pushed",
        "a new note typed here; the server has it and the pill is back to synced",
        &screen,
    );

    // 9. The server goes away: the note stays here and the pill says so; it comes back.
    api.set_down(true);
    session.send(" and more");
    let screen = wait_for_pill(&session, "saved locally · retry sync");
    evidence.keep("offline", "the server is down: typed text is kept on this device", &screen);
    api.set_down(false);
    session.send(keys::F5);
    api.wait_for("the rest of the note on the server", |api| {
        api.notes().iter().any(|note| note.content() == "written in the terminal and more")
    });
    let screen = wait_for_pill(&session, "synced");
    evidence.keep("recovered", "the server is back and F5 (sync now) uploads what was kept", &screen);

    // Every request went to the fake API; after the first 401s each carried the token.
    let calls = api.api_calls();
    let bearer = Some(format!("Bearer {TOKEN}"));
    let with_token = calls.iter().filter(|call| call.authorization == bearer).count();
    let without = calls.iter().filter(|call| call.authorization.is_none()).count();
    assert_eq!(with_token + without, calls.len(), "a request carried something else");
    assert!(without >= 1 && with_token >= 3, "{without} without a token, {with_token} with it");
    let first_with =
        calls.iter().position(|call| call.authorization == bearer).expect("a request with the token");
    assert!(
        calls[first_with..].iter().all(|call| call.authorization == bearer),
        "a later request lost the token"
    );

    // Whatever sockets the process holds, both ends are on this machine.
    let sockets = internet_sockets(session.pid());
    assert!(sockets.iter().all(|name| is_loopback_socket(name)), "{sockets:?}");

    // The token went to the terminal as bullets only: it is nowhere in what the app wrote.
    let written = String::from_utf8_lossy(&session.raw()).into_owned();
    assert!(!written.contains(TOKEN), "the token was written to the terminal");

    let facts = format!(
        "facts checked by the test\n{}\n\
         server in this run: {} (raven-testkit's fake API, on loopback)\n\
         requests it received: {} — {without} without a token (answered 401), {with_token} with it\n\
         internet sockets of the app at launch: none; at the end: {sockets:?}\n\
         the token is absent from every byte the app wrote to the terminal ({} bytes)",
        "=".repeat(100),
        api.url(),
        calls.len(),
        session.raw().len(),
    );
    evidence.finish(&session, &facts);
    quit(session);
}
