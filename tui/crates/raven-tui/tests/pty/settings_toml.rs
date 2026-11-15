//! v2 V1 on the real binary: `~/.raven` made on a fresh home (0700, a commented settings.toml
//! 0600), `raven-tui settings set api_token -` reading stdin and sync using what it wrote, the
//! move from the v1 folder (a SIGKILL at every step leaves the old folder intact and the next
//! start completes; a v1 app still running refuses it), a dev run touching only `dev/`, and the
//! environment's secrets never reaching a file.
//!
//! Every run here has its own temp `HOME`, and names its v1 folder with `RAVEN_TUI_LEGACY_DIR`
//! (also inside the temp dir): nothing looks at the real home directory.

use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};

use raven_store::migrate::Step;
use raven_testkit::legacy;
use raven_testkit::{FakeApi, TempData};

use crate::sync::{internet_sockets, is_loopback_socket, quit, wait_for_pill};
use crate::{BIN, start_with};

const TOKEN: &str = "pty-settings-token";

/// The binary outside a terminal (`raven-tui settings …`), with `home` as its home directory
/// and no data-dir override, as the owner runs it.
pub(crate) fn cli(home: &Path, args: &[&str], env: &[(&str, &str)], stdin: Option<&str>) -> Output {
    let mut command = Command::new(BIN);
    command
        .args(args)
        .env_clear()
        .env("PATH", std::env::var_os("PATH").unwrap_or_default())
        .env("HOME", home)
        .env("RAVEN_TUI_LEGACY_DIR", home.join("no-v1-folder"))
        .env("RAVEN_TUI_LOOPBACK_ONLY", "1")
        .stdin(if stdin.is_some() { Stdio::piped() } else { Stdio::null() })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    for (key, value) in env {
        command.env(key, value);
    }
    let mut child = command.spawn().expect("the binary runs");
    if let Some(text) = stdin {
        child.stdin.take().expect("stdin").write_all(text.as_bytes()).expect("stdin is written");
    }
    child.wait_with_output().expect("the binary ends")
}

fn mode(path: &Path) -> Option<u32> {
    raven_store::fsx::mode(path)
}

/// Every file under `dir` that holds `needle`.
fn files_holding(dir: &Path, needle: &str) -> Vec<String> {
    legacy::snapshot(dir)
        .into_iter()
        .filter(|(_, bytes)| bytes.windows(needle.len()).any(|window| window == needle.as_bytes()))
        .map(|(name, _)| name)
        .collect()
}

#[test]
fn a_fresh_home_gets_dot_raven_owner_only_with_the_commented_template() {
    let data = TempData::new();
    let home = data.path().join("home");
    std::fs::create_dir_all(&home).expect("a home");
    let output = cli(&home, &["settings", "path"], &[], None);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    let path = home.join(".raven/settings.toml");
    assert_eq!(String::from_utf8_lossy(&output.stdout).trim(), path.display().to_string());
    assert_eq!(mode(&home.join(".raven")), Some(0o700));
    assert_eq!(mode(&path), Some(0o600));
    assert_eq!(std::fs::read_to_string(&path).expect("settings.toml"), raven_store::settings::TEMPLATE);

    // The app itself on a pty, with the same home and no override: it uses ~/.raven.
    let session = start_with(
        &data,
        100,
        30,
        &[
            ("HOME", &home.to_string_lossy()),
            ("RAVEN_USER_DATA_DIR", ""),
            ("RAVEN_TUI_LEGACY_DIR", &home.join("no-v1-folder").to_string_lossy()),
        ],
    );
    session.wait_for_text("no notes yet");
    quit(session);
    let raven = home.join(".raven");
    for file in ["raven.db", "settings.toml"] {
        assert_eq!(mode(&raven.join(file)), Some(0o600), "{file}");
    }
    assert_eq!(mode(&raven.join("blobs")), Some(0o700));
    assert!(!data.path().join("raven.db").exists(), "nothing outside ~/.raven");
}

/// The plan's real-pty check: `settings set api_token -` with stdin, then a launch against the
/// fake API whose sync carries it.
#[test]
fn settings_set_reads_a_secret_from_stdin_and_sync_uses_it() {
    let data = TempData::new();
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let output = cli(
        data.path(),
        &["settings", "set", "api_token", "-"],
        &[("RAVEN_USER_DATA_DIR", &data.path().to_string_lossy())],
        Some(&format!("{TOKEN}\n")),
    );
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(output.status.success(), "{stdout}{}", String::from_utf8_lossy(&output.stderr));
    assert!(stdout.starts_with("api_token = (hidden)"), "{stdout}");
    assert!(!stdout.contains(TOKEN), "the secret is never echoed");
    let toml = std::fs::read_to_string(data.path().join("settings.toml")).expect("settings.toml");
    assert_eq!(
        toml,
        raven_store::settings::TEMPLATE.replace("api_token = \"\"", &format!("api_token = \"{TOKEN}\""))
    );
    assert_eq!(mode(&data.path().join("settings.toml")), Some(0o600));

    // A value that would break the file is refused and changes nothing.
    let output = cli(
        data.path(),
        &["settings", "set", "refine.effort", "max"],
        &[("RAVEN_USER_DATA_DIR", &data.path().to_string_lossy())],
        None,
    );
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stderr).contains("refine.effort: expected one of"));

    let mut session = start_with(&data, 100, 30, &[("RAVEN_TEST_API_URL", &api.url())]);
    wait_for_pill(&session, "synced");
    session.send(crate::keys::NEW);
    session.wait_for_text("new note (1)");
    session.send("token from stdin");
    api.wait_for("the note on the server", |api| {
        api.notes().iter().any(|note| note.content() == "token from stdin")
    });
    let bearer = Some(format!("Bearer {TOKEN}"));
    let calls = api.api_calls();
    assert!(!calls.is_empty() && calls.iter().all(|call| call.authorization == bearer), "{calls:?}");
    assert!(!String::from_utf8_lossy(&session.raw()).contains(TOKEN), "the token reached the terminal");
    let sockets = internet_sockets(session.pid());
    assert!(sockets.iter().all(|name| is_loopback_socket(name)), "{sockets:?}");
    quit(session);

    // `settings check` asks the same server with the token, and says so in one line each.
    let output = cli(
        data.path(),
        &["settings", "check"],
        &[("RAVEN_USER_DATA_DIR", &data.path().to_string_lossy()), ("RAVEN_TEST_API_URL", &api.url())],
        None,
    );
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(output.status.success(), "{stdout}");
    assert!(stdout.contains("connected — the server accepted the api token."), "{stdout}");
    assert!(stdout.contains("no openai_api_key yet"), "{stdout}");
    assert!(!stdout.contains(TOKEN));
}

/// Sets up a home with a v1 folder in it; returns (home, v1 folder, its files before).
fn v1_home(data: &TempData) -> (PathBuf, PathBuf, std::collections::BTreeMap<String, Vec<u8>>) {
    let home = data.path().join("home");
    let old = home.join("Library/Application Support/com.twozero.tui");
    legacy::build(&old);
    let before = legacy::snapshot(&old);
    (home, old, before)
}

fn migrate_env(old: &Path) -> Vec<(&'static str, String)> {
    vec![("RAVEN_TUI_LEGACY_DIR", old.to_string_lossy().into_owned())]
}

fn assert_moved(home: &Path, old: &Path, before: &std::collections::BTreeMap<String, Vec<u8>>) {
    assert!(!old.exists(), "the v1 folder was renamed");
    let parent = old.parent().expect("a parent");
    let kept: Vec<PathBuf> = std::fs::read_dir(parent)
        .expect("lists")
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| path.to_string_lossy().contains("com.twozero.tui.migrated-"))
        .collect();
    assert_eq!(kept.len(), 1, "{kept:?}");
    assert_eq!(&legacy::snapshot(&kept[0]), before, "the v1 folder is byte for byte what it was");
    let db = home.join(".raven/raven.db");
    for table in ["notes", "files", "sync_state"] {
        assert_eq!(legacy::rows(&db, table), legacy::rows(&kept[0].join("twozero.db"), table), "{table}");
    }
    assert_eq!(legacy::rows(&db, "notes").len(), 15, "the -wal rows came too");
    let toml = std::fs::read_to_string(home.join(".raven/settings.toml")).expect("settings.toml");
    assert!(toml.contains(legacy::TOKEN) && toml.contains(legacy::SERVER));
    assert!(files_holding(&home.join(".raven"), legacy::ANTHROPIC_KEY).is_empty(), "the anthropic key moved");
}

/// The matrix on the real binary: SIGKILL at each step, then a normal start.
#[cfg(unix)]
#[test]
fn a_sigkill_at_every_step_of_the_move_leaves_the_v1_folder_intact_and_the_next_start_completes() {
    use std::os::unix::process::ExitStatusExt as _;
    for step in Step::ALL {
        let data = TempData::new();
        let (home, old, before) = v1_home(&data);
        let mut env = migrate_env(&old);
        env.push((raven_tui::settings_cli::KILL_AT_ENV, step.name().to_owned()));
        let env_refs: Vec<(&str, &str)> = env.iter().map(|(key, value)| (*key, value.as_str())).collect();
        let output = cli(&home, &["settings", "path"], &env_refs, None);
        assert_eq!(output.status.signal(), Some(9), "{step:?}: killed: {:?}", output.status);
        assert_eq!(legacy::snapshot(&old), before, "{step:?}: the v1 folder changed");
        if step != Step::Committed {
            assert!(!home.join(".raven").exists(), "{step:?}: ~/.raven before the commit");
        }
        let env_refs: Vec<(&str, &str)> =
            env_refs.iter().filter(|(key, _)| *key == "RAVEN_TUI_LEGACY_DIR").copied().collect();
        let output = cli(&home, &["settings", "path"], &env_refs, None);
        let stderr = String::from_utf8_lossy(&output.stderr);
        assert!(output.status.success(), "{step:?}: {stderr}");
        assert!(stderr.contains("the old folder is kept as"), "{step:?}: {stderr}");
        assert_moved(&home, &old, &before);
    }
}

#[test]
fn the_app_starts_on_the_moved_notes_and_says_where_the_old_folder_went() {
    let data = TempData::new();
    let (home, old, before) = v1_home(&data);
    let session = start_with(
        &data,
        120,
        40,
        &[
            ("HOME", &home.to_string_lossy()),
            ("RAVEN_USER_DATA_DIR", ""),
            ("RAVEN_TUI_LEGACY_DIR", &old.to_string_lossy()),
            // The server the v1 database synced with (nothing listens there): the cursor stays.
            ("RAVEN_TEST_API_URL", legacy::SERVER),
        ],
    );
    // All fifteen notes, the three that were only in the v1 -wal among them.
    let screen = session.wait_for_text("new note (15)");
    assert!(screen.contains("15 notes"), "{screen}");
    assert!(screen.contains("moved raven-tui"), "{screen}");
    quit(session);
    assert_moved(&home, &old, &before);
}

#[test]
fn a_v1_app_still_running_refuses_the_move_and_changes_nothing() {
    let data = TempData::new();
    let (home, old, before) = v1_home(&data);
    let lock = std::fs::OpenOptions::new().write(true).open(old.join("lock")).expect("the lock");
    lock.try_lock().expect("held as a v1 app holds it");
    let env = migrate_env(&old);
    let env_refs: Vec<(&str, &str)> = env.iter().map(|(key, value)| (*key, value.as_str())).collect();
    let output = cli(&home, &["settings", "path"], &env_refs, None);
    assert!(!output.status.success());
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.contains("raven-tui is still running from the old folder"), "{stderr}");
    assert_eq!(legacy::snapshot(&old), before);
    assert!(!home.join(".raven").exists());
    drop(lock);
}

/// D5 and the rule that the environment's values are never written.
#[test]
fn a_dev_run_touches_only_dev_and_environment_secrets_reach_no_file() {
    let data = TempData::new();
    let api = FakeApi::start();
    let secrets =
        [("RAVEN_API_TOKEN", "env-token-never-written"), ("OPENAI_API_KEY", "sk-env-never-written")];
    let mut env = vec![("IS_DEV", "true")];
    let url = api.url();
    env.push(("RAVEN_TEST_API_URL", &url));
    env.extend(secrets);
    let mut session = start_with(&data, 100, 30, &env);
    wait_for_pill(&session, "synced");
    session.send(crate::keys::NEW);
    session.wait_for_text("new note (1)");
    session.send("dev only");
    api.wait_for("the dev note", |api| api.notes().iter().any(|note| note.content() == "dev only"));
    quit(session);
    let mut top: Vec<String> = std::fs::read_dir(data.path())
        .expect("lists")
        .flatten()
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .collect();
    top.sort();
    assert_eq!(top, ["dev"], "a dev run wrote outside dev/");
    assert!(data.path().join("dev/raven.db").exists() && data.path().join("dev/settings.toml").exists());
    for (name, value) in secrets {
        assert!(files_holding(data.path(), value).is_empty(), "{name} was written");
    }
    let bearer = Some("Bearer env-token-never-written".to_owned());
    assert!(api.api_calls().iter().all(|call| call.authorization == bearer));
}

/// `make tui` on the owner's first launch: a dev run with the v1 folder present and no data-dir
/// override never moves it and writes only `~/.raven/dev/`. The normal start after it moves it.
#[test]
fn a_dev_run_with_the_v1_folder_present_never_moves_it_and_writes_only_dev() {
    let data = TempData::new();
    let (home, old, before) = v1_home(&data);
    let api = FakeApi::start();
    let url = api.url();
    let home_text = home.to_string_lossy().into_owned();
    let old_text = old.to_string_lossy().into_owned();
    let dev_env = [
        ("HOME", home_text.as_str()),
        ("RAVEN_USER_DATA_DIR", ""),
        ("RAVEN_TUI_LEGACY_DIR", old_text.as_str()),
        ("IS_DEV", "true"),
        ("RAVEN_TEST_API_URL", url.as_str()),
    ];
    // The CLI first, then the app on a pty.
    let output = cli(&home, &["settings", "path"], &dev_env[2..], None);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        home.join(".raven/dev/settings.toml").display().to_string()
    );
    let mut session = start_with(&data, 100, 30, &dev_env);
    session.wait_for_text("no notes yet");
    session.send(crate::keys::NEW);
    session.wait_for_text("new note (1)");
    session.send("a dev note");
    api.wait_for("the dev note", |api| api.notes().iter().any(|note| note.content() == "a dev note"));
    let screen = session.screen();
    assert!(!screen.contains("moved raven-tui"), "{screen}");
    quit(session);

    assert_eq!(legacy::snapshot(&old), before, "the v1 folder is byte for byte what it was");
    let mut top: Vec<String> = std::fs::read_dir(home.join(".raven"))
        .expect("~/.raven")
        .flatten()
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .collect();
    top.sort();
    assert_eq!(top, ["dev"], "a dev run wrote outside ~/.raven/dev/");
    assert!(home.join(".raven/dev/raven.db").exists());

    // The normal start that follows moves the v1 folder in, next to the dev run's dev/.
    let output = cli(&home, &["settings", "path"], &dev_env[2..3], None);
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(output.status.success() && stderr.contains("the old folder is kept as"), "{stderr}");
    assert_moved(&home, &old, &before);
}
