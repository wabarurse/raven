//! ✦ refine on the real binary (R1–R3, v2 V2), against a fake OpenAI API on this machine
//! (`RAVEN_TEST_OPENAI_URL`): without a key the bar says where to add one; the key goes into
//! settings.toml the way the owner puts it there (`raven-tui settings set openai_api_key -`,
//! from stdin) and is never shown; a note is refined and reverted; `raven-tui settings check`
//! proves the key against the fake; and the process's sockets — read from the OS, not from the
//! app — stay on loopback. More runs have no fake to talk to: the guard every test run carries
//! keeps them off `api.openai.com`.
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, every screen the tests look at is also written there
//! (`refine/…`, `refine-guard/…`), as evidence.

use std::fmt::Write as _;
use std::path::PathBuf;

use raven_testkit::pty::Session;
use raven_testkit::{FakeOpenAi, TempData};

use crate::Keys as _;
use crate::settings_toml::cli;
use crate::sync::{internet_sockets, is_loopback_socket};
use crate::{keys, start_with};

/// Shift+R: refine (v2 §1.3).
pub(crate) const REFINE: &str = "R";
/// `u`: the refine is one undo step, so `u` reverts it.
pub(crate) const UNDO: &str = "u";
/// `:export`: the path prompt.
pub(crate) const EXPORT: &str = ":export\r";
const KEY: &str = "sk-proj-pty-secret-0123456789";
const ROUGH_1: &str = "met w/ sam abt the roadmap - need too ship sync first";
const ROUGH_2: &str = "todo ask jess abt settings";
const REFINED: &str = "## Roadmap meeting with Sam\n\n- We need to ship **sync** first.\n\n## To do\n\n- [ ] Ask Jess about settings.\n";
const NO_KEY: &str = "add openai_api_key to ~/.raven/settings.toml (:settings).";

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
    session.send(keys::NEW);
    session.wait_for_text("new note (1)");
    session.send(lines[0]);
    session.send(keys::ENTER);
    session.send(lines[1]);
    session.wait_for_text(lines[1]);
    // Normal mode, where `R` refines (a lone Esc: its own read).
    std::thread::sleep(std::time::Duration::from_millis(80));
    session.send(keys::ESC);
    session.wait_for_text("NORMAL");
    session
}

fn quit(mut session: Session) {
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|window| window == needle)
}

#[test]
fn a_key_set_from_stdin_refines_a_note_and_revert_puts_it_back() {
    let openai = FakeOpenAi::start();
    openai.reply(REFINED);
    let url = openai.url();
    let data = TempData::new();
    let dir = data.path().to_string_lossy().into_owned();
    let mut evidence = Evidence::new("refine");
    let mut session = start_with_note(&data, &[("RAVEN_TEST_OPENAI_URL", &url)], [ROUGH_1, ROUGH_2]);

    // Without a key the bar says where to add one, and nothing is sent.
    session.send(REFINE);
    let screen = session.wait_for_text(NO_KEY);
    evidence.keep("no-key", "R without a key: the bar says where to add one", &screen);
    session.send(keys::ESC);
    session.wait_for("the bar to close", |screen| !screen.contains(NO_KEY));
    quit(session);
    assert!(openai.calls().is_empty(), "nothing was sent without a key");

    // The key, the way the owner sets it: from stdin, so it is in no shell history.
    let output = cli(
        data.path(),
        &["settings", "set", "openai_api_key", "-"],
        &[("RAVEN_USER_DATA_DIR", &dir)],
        Some(&format!("{KEY}\n")),
    );
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(output.status.success(), "{stdout}{}", String::from_utf8_lossy(&output.stderr));
    assert!(!stdout.contains(KEY), "the key is never echoed: {stdout}");
    let settings = data.path().join("settings.toml");
    assert_eq!(raven_store::fsx::mode(&settings), Some(0o600));
    assert!(
        std::fs::read_to_string(&settings)
            .expect("settings.toml")
            .contains(&format!("openai_api_key = \"{KEY}\""))
    );

    // `settings check` proves it against the fake: `GET /v1/models/gpt-6-luna`.
    let output = cli(
        data.path(),
        &["settings", "check"],
        &[
            ("RAVEN_USER_DATA_DIR", &dir),
            ("RAVEN_TEST_OPENAI_URL", &url),
            ("RAVEN_TEST_API_URL", "http://127.0.0.1:9"),
        ],
        None,
    );
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(stdout.contains("ok    openai    gpt-6-luna · the key works"), "{stdout}");
    assert!(!stdout.contains(KEY), "{stdout}");
    let checks = openai.checks();
    assert_eq!(checks.len(), 1);
    assert_eq!((checks[0].path.as_str(), checks[0].api_key()), ("/v1/models/gpt-6-luna", Some(KEY)));

    let mut session = start_with(&data, 110, 32, &[("RAVEN_TEST_OPENAI_URL", &url)]);
    session.wait_for_text("new note (1)");
    session.send(keys::ENTER);

    // In the note: refine. The result lands in the note with the "refined · revert" bar.
    session.wait_for_text(ROUGH_2);
    session.send(REFINE);
    let screen = session
        .wait_for("the refine to land", |screen| screen.contains("refined") && screen.contains("u revert"));
    assert!(
        screen.contains("roadmap meeting with sam") && screen.contains("ask jess about settings."),
        "{screen}"
    );
    assert!(!screen.contains("need too ship"), "{screen}");
    assert!(screen.contains("$0.0009"), "what it cost is on the bar:\n{screen}");
    evidence.keep("refined", "R: the refined text is in the note, with the bar and what it cost", &screen);
    let completions = openai.completions();
    assert_eq!(completions.len(), 1);
    let call = &completions[0];
    assert_eq!(call.api_key(), Some(KEY));
    assert_eq!(call.body["model"], "gpt-6-luna");
    assert_eq!(call.body["store"], false);
    assert_eq!(call.body["reasoning"]["effort"], "low");
    assert!(call.prompt().ends_with(&format!("{ROUGH_1}\n{ROUGH_2}")), "{}", call.prompt());
    // While the run was talking to "OpenAI", every socket it held was on this machine.
    let sockets = internet_sockets(session.pid());
    assert!(sockets.iter().all(|name| is_loopback_socket(name)), "{sockets:?}");

    // Revert puts the rough text back.
    session.send(UNDO);
    let screen =
        session.wait_for("the revert", |screen| screen.contains(ROUGH_2) && !screen.contains("u revert"));
    evidence.keep("reverted", "u: the note is what it was", &screen);

    // Nothing the app ever wrote to the terminal holds the key.
    assert!(!contains(&session.raw(), KEY.as_bytes()), "the key reached the terminal");
    evidence.finish(
        &session,
        &format!(
            "facts: fake openai at {url}; requests it got: {:?}; sockets during the run: {sockets:?}; \
             settings.toml mode 0600; the key is nowhere in the session's output",
            openai.calls().iter().map(|call| format!("{} {}", call.method, call.path)).collect::<Vec<_>>()
        ),
    );
    quit(session);
}

/// A key OpenAI does not accept reads as such, on the bar and in `settings check`.
#[test]
fn a_rejected_key_says_so() {
    let openai = FakeOpenAi::start();
    openai.refuse_key(KEY);
    let url = openai.url();
    let data = TempData::new();
    let mut evidence = Evidence::new("refine-rejected");
    let mut session = start_with_note(
        &data,
        &[("RAVEN_TEST_OPENAI_URL", &url), ("OPENAI_API_KEY", KEY)],
        [ROUGH_1, ROUGH_2],
    );
    session.send(REFINE);
    let screen = session.wait_for_text("openai did not accept that api key.");
    assert!(screen.contains(ROUGH_1), "the note is untouched:\n{screen}");
    evidence.keep("rejected", "R with a key openai refuses", &screen);
    assert!(!contains(&session.raw(), KEY.as_bytes()));
    evidence.finish(&session, "facts: 401 from the fake; the key is nowhere in the output");
    quit(session);

    let output = cli(
        data.path(),
        &["settings", "check"],
        &[
            ("RAVEN_USER_DATA_DIR", &data.path().to_string_lossy()),
            ("RAVEN_TEST_OPENAI_URL", &url),
            ("RAVEN_TEST_API_URL", "http://127.0.0.1:9"),
            ("OPENAI_API_KEY", KEY),
        ],
        None,
    );
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(!output.status.success());
    assert!(
        stdout.contains(
            "FAIL  openai    gpt-6-luna · openai did not accept that api key. (key from OPENAI_API_KEY)"
        ),
        "{stdout}"
    );
    // The environment's key was used and never written.
    let toml = std::fs::read_to_string(data.path().join("settings.toml")).expect("settings.toml");
    assert!(toml.contains("openai_api_key = \"\""), "{toml}");
}

/// The proof that a test run — and any binary a test starts — cannot reach OpenAI: with the
/// loopback guard on (every pty session has it) and no fake named, or one that is not on this
/// machine, the request is refused before a socket is opened.
#[test]
fn a_guarded_run_cannot_reach_api_openai_com() {
    let mut evidence = Evidence::new("refine-guard");
    for (case, env) in [
        ("no RAVEN_TEST_OPENAI_URL", vec![("OPENAI_API_KEY", KEY)]),
        (
            "a test url that is not loopback",
            vec![("OPENAI_API_KEY", KEY), ("RAVEN_TEST_OPENAI_URL", "https://api.openai.com")],
        ),
    ] {
        let data = TempData::new();
        let mut session = start_with_note(&data, &env, [ROUGH_1, ROUGH_2]);
        session.send(REFINE);
        let screen = session.wait_for_text("could not reach openai: blocked a request to");
        assert!(screen.contains(ROUGH_1), "the note is untouched:\n{screen}");
        evidence.keep("blocked", &format!("{case}: R is refused by the loopback guard"), &screen);
        assert_eq!(internet_sockets(session.pid()), [] as [&str; 0], "the app holds no internet socket");

        // The key came from the environment: it is used for the run and never stored or shown.
        let toml = std::fs::read_to_string(data.path().join("settings.toml")).unwrap_or_default();
        assert!(!toml.contains(KEY));
        assert!(!data.path().join("anthropic-api-key").exists(), "no key file of any kind");
        assert!(!contains(&session.raw(), KEY.as_bytes()));
        evidence.finish(&session, "facts: no internet socket was opened; no key was written");
        quit(session);
    }
}
