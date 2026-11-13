//! `raven-tui --self-test` (S15): checks the native half without taking over the terminal,
//! prints a report and says whether everything passed. It reads the real data dir but writes
//! only scratch files it removes again, and it sends no request.

use std::fmt::Write as _;
use std::path::Path;

use raven_core::ident::APP_NAME;
use raven_net::{HttpClient, Method, PROD_API_URL, Policy, resolve_api_url};
use raven_store::schema::{SCHEMA_VERSION, user_version};
use raven_store::{DataDir, NoteWrite, RunEnv, Settings, Store};

pub struct Report {
    pub text: String,
    pub passed: bool,
}

type Check = Result<String, String>;

fn text<E: std::fmt::Display>(error: E) -> String {
    error.to_string()
}

fn check_store(data: &DataDir) -> Check {
    // The round trip runs on a scratch database next to the real one: same directory, same
    // SQLite, same migrations, none of the user's rows.
    let scratch = data.root().join(format!("self-test-{}.db", std::process::id()));
    let result = (|| {
        let mut store = Store::open(&scratch).map_err(text)?;
        let version = user_version(store.connection()).map_err(text)?;
        if version != SCHEMA_VERSION {
            return Err(format!("schema v{version}, expected v{SCHEMA_VERSION}"));
        }
        let note = store.create_note(&NoteWrite::default()).map_err(text)?;
        store.update_note(&note.id, &NoteWrite::content("self-test ✓")).map_err(text)?;
        let read = store.get_note(&note.id).map_err(text)?.ok_or("the note written was not read back")?;
        if read.content != "self-test ✓" || read.title != "new note (1)" {
            return Err(format!("read back {:?} / {:?}", read.title, read.content));
        }
        Ok(())
    })();
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", scratch.display()));
    }
    result?;
    let store = Store::open(&data.db_path()).map_err(text)?;
    let count = store.list_notes().map_err(text)?.len();
    Ok(format!("{} · schema v{SCHEMA_VERSION} · {count} notes · write, read", data.db_path().display()))
}

fn check_blobs(dir: &Path) -> Check {
    let probe = dir.join(format!("self-test-{}", std::process::id()));
    let result = (|| {
        std::fs::write(&probe, b"raven").map_err(text)?;
        let read = std::fs::read(&probe).map_err(text)?;
        if read != b"raven" {
            return Err("the bytes written were not read back".to_owned());
        }
        Ok(())
    })();
    let _ = std::fs::remove_file(&probe);
    result?;
    Ok(format!("{} · write, read, remove", dir.display()))
}

fn check_guard() -> Check {
    let client = HttpClient::new(Policy::LoopbackOnly).map_err(text)?;
    if client.request(Method::GET, PROD_API_URL).is_ok() {
        return Err("a request to the production server was not refused".to_owned());
    }
    if client.blocked() != [PROD_API_URL] || client.requests() != 0 {
        return Err("the refused request was not recorded".to_owned());
    }
    Ok("a request leaving loopback is refused and recorded · 0 requests sent".to_owned())
}

/// Runs the checks. `var` reads the environment.
pub fn run(env: &RunEnv, var: impl Fn(&str) -> Option<String>) -> Report {
    let mut checks: Vec<(&str, Check)> = Vec::new();
    match DataDir::resolve(env).and_then(|data| data.create().map(|()| data)) {
        Err(error) => checks.push(("data dir", Err(error.to_string()))),
        Ok(data) => {
            checks.push(("data dir", Ok(data.root().display().to_string())));
            checks.push(("store", check_store(&data)));
            checks.push(("blobs", check_blobs(&data.blobs_dir())));
            let settings = Settings::load(&data.settings_path());
            let saved_server = settings
                .as_ref()
                .ok()
                .and_then(|settings| settings.get_str("twozero.server").map(str::to_owned));
            checks.push((
                "settings",
                settings.map(|_| data.settings_path().display().to_string()).map_err(text),
            ));
            let server = resolve_api_url(
                var("RAVEN_TEST_API_URL").as_deref(),
                saved_server.as_deref(),
                var("RAVEN_API_URL").as_deref(),
                env.is_dev,
            );
            // Nothing talks to the server before sync lands (phase 3); the address is reported, not contacted.
            checks.push(("server", Ok(format!("{server} · not contacted"))));
        }
    }
    checks.push(("network guard", check_guard()));

    let passed = checks.iter().all(|(_, check)| check.is_ok());
    let mut out = format!("{APP_NAME} {} self-test\n", env!("CARGO_PKG_VERSION"));
    for (name, check) in &checks {
        let (mark, detail) = match check {
            Ok(detail) => ("ok  ", detail),
            Err(detail) => ("FAIL", detail),
        };
        let _ = writeln!(out, "  {mark}  {name:<14} {detail}");
    }
    let _ = writeln!(out, "{}", if passed { "self-test passed" } else { "self-test FAILED" });
    Report { text: out, passed }
}
