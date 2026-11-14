//! ✦ refine on the real binary (R1–R3), against a fake Anthropic API on this machine
//! (`RAVEN_TEST_ANTHROPIC_URL`): the key is saved in settings and never shown, a note is refined
//! and reverted, and the process's sockets — read from the OS, not from the app — stay on
//! loopback. A second run has no fake to talk to: the guard every test run carries keeps it off
//! `api.anthropic.com`.
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, every screen the tests look at is also written there
//! (`refine/…`, `refine-guard/…`), as evidence.

use std::fmt::Write as _;
use std::path::PathBuf;

use raven_testkit::pty::Session;
use raven_testkit::{FakeAnthropic, TempData};

use crate::sync::{cell_of, internet_sockets, is_loopback_socket, until};
use crate::{keys, start_with};

pub(crate) const ALT_R: &str = "\x1br";
pub(crate) const ALT_U: &str = "\x1bu";
pub(crate) const ALT_P: &str = "\x1bp";
const KEY: &str = "sk-ant-pty-secret-0123456789";
const ROUGH_1: &str = "met w/ sam abt the roadmap - need too ship sync first";
const ROUGH_2: &str = "todo ask jess abt settings";
const REFINED: &str = "## Roadmap meeting with Sam\n\n- We need to ship **sync** first.\n\n## To do\n\n- [ ] Ask Jess about settings.\n";
const READY: &str = "ready · claude haiku 5.5 through your api key";

/// Screens a test has asserted on, kept when `RAVEN_TUI_EVIDENCE_DIR` is set.
pub(crate) struct Evidence {
    dir: Option<PathBuf>,
    step: usize,
    transcript: String,
}

impl Evidence {
    pub(crate) fn new(name: &str) -> Self {
        let dir = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(|dir| PathBuf::from(dir).join(name));
        if let Some(dir) = &dir {
            std::fs::create_dir_all(dir).expect("the evidence dir can be made");
        }
        Self { dir, step: 0, transcript: String::new() }
    }

    pub(crate) fn dir(&self) -> Option<&PathBuf> {
        self.dir.as_ref()
    }

    pub(crate) fn keep(&mut self, name: &str, what: &str, screen: &str) {
        self.step += 1;
        let entry = format!("[{:02}] {what}\n{}\n{screen}\n", self.step, "=".repeat(100));
        if let Some(dir) = &self.dir {
            std::fs::write(dir.join(format!("{:02}-{name}.txt", self.step)), &entry)
                .expect("evidence is written");
        }
        let _ = writeln!(self.transcript, "{entry}");
    }

    pub(crate) fn finish(&self, session: &Session, facts: &str) {
        if let Some(dir) = &self.dir {
            std::fs::write(dir.join("transcript.txt"), format!("{}{facts}\n", self.transcript))
                .expect("the transcript is written");
            std::fs::write(dir.join("session.ansi"), session.raw()).expect("the raw output is written");
        }
    }
}

/// Starts the app, makes a note and types the two rough lines into it.
pub(crate) fn start_with_note(data: &TempData, env: &[(&str, &str)], lines: [&str; 2]) -> Session {
    let mut session = start_with(data, 110, 32, env);
    session.wait_for_text("no notes yet");
    session.send("+");
    session.wait_for_text("new note (1)");
    session.send(lines[0]);
    session.send(keys::ENTER);
    session.send(lines[1]);
    session.wait_for_text(lines[1]);
    session
}

fn quit(mut session: Session) {
    session.send(keys::CTRL_Q);
    assert_eq!(session.wait_exit(), 0);
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|window| window == needle)
}

#[test]
fn a_key_saved_in_settings_refines_a_note_and_revert_puts_it_back() {
    let anthropic = FakeAnthropic::start();
    anthropic.reply(REFINED);
    let url = anthropic.url();
    let data = TempData::new();
    let mut evidence = Evidence::new("refine");
    let mut session = start_with_note(&data, &[("RAVEN_TEST_ANTHROPIC_URL", &url)], [ROUGH_1, ROUGH_2]);

    // Without a key the bar says where to add one.
    session.send(ALT_R);
    let screen = session.wait_for_text("add your anthropic api key in settings → refine.");
    evidence.keep("no-key", "alt-r without a key: the bar says where to add one", &screen);
    session.send(keys::ESC);
    session.wait_for("the bar to close", |screen| !screen.contains("add your anthropic api key"));

    // Settings → refine: the key is typed (bullets), saved, checked, ready.
    session.send(keys::F2);
    let screen = session.wait_for_text("raven server");
    // The section list's "refine": the focus goes to the key field, and the section scrolls up.
    let (column, row) = cell_of(&screen, "refine");
    session.send(&keys::click(column, row));
    // (The refine that had no key left the status reading as the desktop's does: the key
    // "could not be used".)
    session.wait_for_text("could not use that key: add your anthropic api key in settings → refine.");
    session.send(KEY);
    let screen = session.wait_for_text(&"•".repeat(KEY.chars().count()));
    assert!(!screen.contains(KEY), "{screen}");
    evidence.keep("key-typed", "settings → refine: the key being typed is bullets", &screen);
    session.send(keys::ENTER);
    let screen = session.wait_for_text(READY);
    assert!(screen.contains("remove key") && !screen.contains("sk-ant-…"), "{screen}");
    evidence.keep("key-ready", "saved and checked against the fake Anthropic API: ready", &screen);
    let checks = anthropic.checks();
    assert_eq!(checks.len(), 1);
    assert_eq!(checks[0].api_key.as_deref(), Some(KEY));

    // The key is in an owner-only file in this run's data dir.
    let file = data.path().join("anthropic-api-key");
    assert_eq!(std::fs::read_to_string(&file).expect("the key file is read"), format!("{KEY}\n"));
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt as _;
        assert_eq!(std::fs::metadata(&file).expect("metadata").permissions().mode() & 0o777, 0o600);
    }

    // Back in the note: refine. The result lands in the note with the "refined · revert" bar.
    session.send(keys::ESC);
    session.wait_for_text(ROUGH_2);
    session.send(ALT_R);
    let screen = session.wait_for("the refine to land", |screen| {
        screen.contains("refined") && screen.contains("revert alt-u")
    });
    assert!(
        screen.contains("roadmap meeting with sam") && screen.contains("ask jess about settings."),
        "{screen}"
    );
    assert!(!screen.contains("need too ship"), "{screen}");
    assert!(screen.contains("≈ $0.0009"), "what it cost is on the bar:\n{screen}");
    evidence.keep(
        "refined",
        "alt-r: the refined text is in the note, with the bar and what it cost",
        &screen,
    );
    let completions = anthropic.completions();
    assert_eq!(completions.len(), 1);
    assert_eq!(completions[0].api_key.as_deref(), Some(KEY));
    assert!(
        completions[0].prompt().ends_with(&format!("{ROUGH_1}\n{ROUGH_2}")),
        "{}",
        completions[0].prompt()
    );
    // While the run was talking to "Anthropic", every socket it held was on this machine.
    let sockets = internet_sockets(session.pid());
    assert!(sockets.iter().all(|name| is_loopback_socket(name)), "{sockets:?}");

    // Revert puts the rough text back.
    session.send(ALT_U);
    let screen =
        session.wait_for("the revert", |screen| screen.contains(ROUGH_2) && !screen.contains("revert alt-u"));
    evidence.keep("reverted", "alt-u: the note is what it was", &screen);

    // Nothing the app ever wrote to the terminal holds the key.
    assert!(!contains(&session.raw(), KEY.as_bytes()), "the key reached the terminal");
    evidence.finish(
        &session,
        &format!(
            "facts: fake anthropic at {url}; requests it got: {:?}; sockets during the run: {sockets:?}; \
             key file mode 0600; the key is nowhere in the session's output",
            anthropic.calls().iter().map(|call| call.path.clone()).collect::<Vec<_>>()
        ),
    );
    quit(session);

    // The key survives a relaunch.
    let mut session = start_with(&data, 110, 32, &[("RAVEN_TEST_ANTHROPIC_URL", &url)]);
    session.wait_for_text("new note (1)");
    session.send(keys::F2);
    // Phase 9 put connections between server and refine: the section list goes to refine.
    let screen = session.wait_for_text("raven server");
    let (column, row) = cell_of(&screen, "refine");
    session.send(&keys::click(column, row));
    session.wait_for_text(READY);
    assert!(!contains(&session.raw(), KEY.as_bytes()));
    quit(session);
}

/// The proof that a test run — and any binary a test starts — cannot reach Anthropic: with the
/// loopback guard on (every pty session has it) and no fake named, or one that is not on this
/// machine, the request is refused before a socket is opened.
#[test]
fn a_guarded_run_cannot_reach_api_anthropic_com() {
    let mut evidence = Evidence::new("refine-guard");
    for (case, env) in [
        ("no RAVEN_TEST_ANTHROPIC_URL", vec![("ANTHROPIC_API_KEY", KEY)]),
        (
            "a test url that is not loopback",
            vec![("ANTHROPIC_API_KEY", KEY), ("RAVEN_TEST_ANTHROPIC_URL", "https://example.com")],
        ),
    ] {
        let data = TempData::new();
        let mut session = start_with_note(&data, &env, [ROUGH_1, ROUGH_2]);
        session.send(ALT_R);
        let screen = session.wait_for_text("could not reach anthropic: blocked a request to");
        assert!(screen.contains(ROUGH_1), "the note is untouched:\n{screen}");
        evidence.keep("blocked", &format!("{case}: alt-r is refused by the loopback guard"), &screen);
        assert_eq!(internet_sockets(session.pid()), [] as [&str; 0], "the app holds no internet socket");

        // The key came from the environment: it is used for the run and never stored or shown.
        session.send(keys::ESC);
        session.wait_for("the bar to close", |screen| !screen.contains("could not reach anthropic"));
        // Phase 9 put connections between server and refine, and a key from the environment
        // leaves refine nothing to focus: a taller terminal shows the whole page.
        session.resize(110, 60);
        session.wait_for("the larger screen", |screen| {
            screen.lines().filter(|line| !line.trim().is_empty()).count() > 0
        });
        std::thread::sleep(std::time::Duration::from_millis(300));
        session.send(keys::F2);
        let screen = session.wait_for("the refine section", |screen| {
            screen.split_whitespace().collect::<Vec<_>>().join(" ").contains("it is not stored")
        });
        assert!(screen.contains("ANTHROPIC_API_KEY") && !screen.contains(KEY), "{screen}");
        evidence.keep("env-key", &format!("{case}: settings says the key is the environment's"), &screen);
        assert!(!data.path().join("anthropic-api-key").exists());
        assert!(!contains(&session.raw(), KEY.as_bytes()));
        session.send(keys::ESC);
        until("settings to close", || !session.screen().contains("it is not stored"));
        evidence.finish(&session, "facts: no internet socket was opened; no key file was written");
        quit(session);
    }
}
