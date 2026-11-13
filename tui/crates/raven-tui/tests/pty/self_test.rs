use std::process::{Command, Output};

use raven_testkit::{FakeApi, TempData};

use crate::BIN;

fn self_test(data_dir: &std::path::Path, env: &[(&str, &str)]) -> Output {
    let mut command = Command::new(BIN);
    command
        .arg("--self-test")
        .env_clear()
        .env("RAVEN_HEADLESS", "1")
        .env("RAVEN_USER_DATA_DIR", data_dir)
        .env("RAVEN_TUI_LOOPBACK_ONLY", "1")
        .stdin(std::process::Stdio::null());
    for (key, value) in env {
        command.env(key, value);
    }
    command.output().expect("the binary runs")
}

#[test]
fn the_self_test_passes_on_an_empty_data_dir_and_leaves_it_clean() {
    let data = TempData::new();
    let api = FakeApi::start();
    let output = self_test(data.path(), &[("RAVEN_TEST_API_URL", &api.url())]);
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(output.status.success(), "{stdout}\n{}", String::from_utf8_lossy(&output.stderr));
    assert!(stdout.ends_with("self-test passed\n"), "{stdout}");
    for check in ["data dir", "store", "blobs", "settings", "api token", "server", "network guard"] {
        let line =
            stdout.lines().find(|line| line.contains(check)).unwrap_or_else(|| panic!("{check}: {stdout}"));
        assert!(line.trim_start().starts_with("ok"), "{line}");
    }
    let pinned = format!(
        "{} · pinned by RAVEN_TEST_API_URL · connected — the server answered without an api token.",
        api.url()
    );
    assert!(stdout.contains(&pinned), "{stdout}");
    assert!(stdout.contains("api token      none stored"), "{stdout}");
    // The pinned server was asked for its health and for "changes since now", nothing else.
    let asked: Vec<String> = api.calls().iter().map(|call| call.path().to_owned()).collect();
    assert_eq!(asked, ["/health", "/api/sync/pull"]);
    assert!(!stdout.contains('\x1b'), "plain text, no escape sequences: {stdout:?}");

    // Its scratch files are gone and it wrote no note of its own.
    let left: Vec<String> = std::fs::read_dir(data.path())
        .expect("the data dir can be listed")
        .map(|entry| entry.expect("an entry").file_name().to_string_lossy().into_owned())
        .filter(|name| name.contains("self-test"))
        .collect();
    assert_eq!(left, [] as [&str; 0]);
    if data.db_path().exists() {
        let store = raven_store::Store::open(&data.db_path()).expect("the database opens");
        assert_eq!(store.list_notes().expect("the notes can be read").len(), 0);
    }
}

#[test]
fn the_self_test_names_the_server_it_would_use_without_contacting_it() {
    // No pinned server: the run resolves to a saved, non-loopback address and only prints it.
    let data = TempData::new();
    std::fs::write(
        data.path().join("settings.json"),
        r#"{"twozero.server":"https://notes.example.invalid"}"#,
    )
    .expect("settings are written");
    let output = self_test(data.path(), &[("RAVEN_API_TOKEN", "sekret-from-env")]);
    let stdout = String::from_utf8_lossy(&output.stdout);
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(output.status.success(), "{stdout}\n{stderr}");
    assert!(stdout.contains("https://notes.example.invalid · not contacted"), "{stdout}");
    assert!(stdout.contains("from RAVEN_API_TOKEN, not stored"), "{stdout}");
    assert!(
        !stdout.contains("sekret-from-env") && !stderr.contains("sekret-from-env"),
        "the token is never printed"
    );
    assert!(!data.path().join("api-token").exists(), "an environment token is never written");
}

#[test]
fn the_self_test_reports_a_rejected_token_on_the_pinned_server() {
    let data = TempData::new();
    let api = FakeApi::start();
    api.require_token(Some("right"));
    let output = self_test(data.path(), &[("RAVEN_TEST_API_URL", &api.url()), ("RAVEN_API_TOKEN", "wrong")]);
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert_eq!(output.status.code(), Some(1), "{stdout}");
    assert!(stdout.contains("the server rejected this api token."), "{stdout}");
    assert!(stdout.ends_with("self-test FAILED\n"), "{stdout}");
}

#[test]
fn the_self_test_fails_loudly_when_the_data_dir_cannot_be_used() {
    let data = TempData::new();
    let file = data.path().join("not-a-directory");
    std::fs::write(&file, "x").expect("a file is written");
    let output = self_test(&file, &[]);
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert_eq!(output.status.code(), Some(1), "{stdout}");
    assert!(stdout.contains("FAIL") && stdout.ends_with("self-test FAILED\n"), "{stdout}");
}
